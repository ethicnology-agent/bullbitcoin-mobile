import 'dart:async';

import 'package:electrum/setup.dart' show ElectrumServersPort;
import 'package:fees/fees.dart';
import 'package:flutter/widgets.dart' show TextStyle, Widget;
import 'package:meta/meta.dart';
import 'package:preferences/preferences.dart' show Preferences;
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/custody.dart';
import 'package:sync/sync.dart' show WalletConnectionPort;

import 'data/auto_swap_settings_repository_impl.dart';
import 'data/boltz_swap_repository.dart';
import 'data/db/boltz_swaps_database.dart' show BoltzSwapsDatabase;
import 'data/db/drift_swap_row_store.dart';
import 'data/swap_integrations.dart';
import 'data/swap_route_setting_repository_impl.dart';
import 'data/swap_server_setting_repository_impl.dart';
import 'data/swap_storage.dart';
import 'data/swap_store_impl.dart';
import 'domain/auto_swap_settings_repository.dart';
import 'domain/boltz_swaps.dart';
import 'domain/entities/auto_swap.dart';
import 'domain/entities/regtest_boltz_profile.dart';
import 'domain/entities/restored_swap.dart';
import 'domain/entities/swap.dart';
import 'domain/entities/swap_failure.dart';
import 'domain/entities/swap_master_key_info.dart';
import 'domain/entities/swap_route.dart';
import 'domain/entities/swap_server.dart';
import 'domain/swap_resolver.dart';
import 'domain/swap_routing.dart';
import 'domain/swap_server_control.dart';
import 'domain/swap_store.dart';
import 'domain/swap_watcher.dart';
import 'domain/swap_startup.dart';
import 'domain/usecases/log_swap_census_usecase.dart';
import 'domain/usecases/retry_swap_usecase.dart';
import 'domain/usecases/rescue_swap_usecase.dart';
import 'domain/usecases/restore_swaps_usecase.dart';
import 'domain/swaps_view_scope.dart';
import 'domain/view_scoped_swap_store.dart';
import 'domain/view_wallet_dependencies.dart';
import 'orders/domain/order_swaps.dart';
import 'log.dart';
import 'swap_engine_switcher.dart';
import 'switchable_swap_engine.dart';
import 'util.dart' show SwapWalletInfo, SwapWalletTx, SwapsException;

/// Automatic swap settings in the canonical swap store, owned by the open
/// wallet view: each view reads and writes only its own settings, and names
/// only recipient wallets it holds.
///
/// Every read and write names its network: the settings form must not resolve
/// the environment on each call, or a switch between populating it and saving
/// it would apply one network's form — recipient wallet included — to another
/// network's row.
abstract interface class AutoSwapSettings {
  @useResult
  Future<Result<AutoSwap, SwapsFailure>> readAutoSwap({
    required LiquidNetwork network,
  });

  @useResult
  Future<Result<void, SwapsFailure>> saveAutoSwap(
    AutoSwap settings, {
    required LiquidNetwork network,
  });
}

/// The provider's swaps recoverable with our rescue key, as the open wallet
/// view may see them: a swap stored for another view, or whose row cannot be
/// read, is omitted.
abstract interface class SwapRestore {
  @useResult
  Future<Result<List<RestorableSwap>, SwapsFailure>> restorableSwaps();
}

/// Rescues a swap the provider restored, into a wallet of the open view.
abstract interface class SwapRescue {
  @useResult
  Future<Result<RescueLockupAmounts, SwapsFailure>> rescueLockupAmounts(
    RestoredSwap restored,
  );

  /// Rescue an entry issued by [SwapRestore.restorableSwaps] in this session.
  /// Stores [restored] if it is not stored yet, paying into
  /// [selectedWalletId], and hands it to the watcher. Every wallet it names
  /// must be held by the open view; any other outcome is a typed failure.
  @useResult
  Future<Result<void, SwapsFailure>> rescueSwap({
    required RestoredSwap restored,
    required String selectedWalletId,
    int? confirmedLockupSat,
  });
}

/// The foreground Boltz engine. Its read, resolution and creation handles
/// stay valid across a switch of environment or server.
final class Swaps
    implements
        SwapServerSettings,
        AutoSwapSettings,
        SwapRouting,
        SwapRestore,
        SwapRescue {
  final SwapServerControl _servers;
  final AutoSwapSettingsRepository _autoSwap;
  final SwapRouting _routing;
  final SwitchableSwapEngine _engine;
  final SwapEngineSwitcher _switcher;
  final SwapStorage _storage;
  final SwapWatcher _watcher;

  /// The wallet view open in the session: foreground reads, commands and
  /// settings are limited to it. Composition injects it; it is never handed
  /// out.
  final SwapsViewScope _views;
  final _rescueViews = Expando<SwapViewFilter>();

  /// The swaps the open view may see. The settlement watcher keeps driving every
  /// stored swap, whichever view is open.
  final SwapStore store;

  final SwapLockupRecorder resolver;
  final BoltzSwaps boltz;
  Future<void>? _closing;

  Swaps._(
    this._servers,
    this._autoSwap,
    this._routing,
    this._engine,
    this._switcher,
    this._storage,
    this._watcher,
    this._views,
  ) : store = ViewScopedSwapStore(_engine, _engine, _views),
      resolver = _SwapResolver(_engine, _views, _watcher),
      boltz = _BoltzSwaps(_engine, _watcher, _views);

  @override
  @useResult
  Future<Result<void, SwapsFailure>> rescueSwap({
    required RestoredSwap restored,
    required String selectedWalletId,
    int? confirmedLockupSat,
  }) async {
    final issuedFor = _rescueViews[restored];
    if (issuedFor == null || !issuedFor.isCurrent) {
      return const Err(SwapsAuthorizationFailure());
    }
    return RescueSwapUsecase(_engine.recovery, _watcher, _views).execute(
      restored: restored,
      selectedWalletId: selectedWalletId,
      issuedFor: issuedFor,
      confirmedLockupSat: confirmedLockupSat,
    );
  }

  @override
  @useResult
  Future<Result<RescueLockupAmounts, SwapsFailure>> rescueLockupAmounts(
    RestoredSwap restored,
  ) async {
    final issuedFor = _rescueViews[restored];
    if (issuedFor == null || !issuedFor.isCurrent) {
      return const Err(SwapsAuthorizationFailure());
    }
    final SwapViewFilter view;
    switch (await SwapViewFilter.open(_views)) {
      case Ok(:final value):
        view = value;
      case Err(:final failure):
        return Err(failure);
    }
    if (!issuedFor.isCurrent || issuedFor.viewId != view.viewId) {
      return const Err(SwapsAuthorizationFailure());
    }
    final result = await _engine.recovery.rescueLockupAmounts(
      restored,
      view: view,
    );
    return switch (await _stillOpen(view)) {
      Ok() => result,
      Err(:final failure) => Err(failure),
    };
  }

  @override
  @useResult
  Future<Result<List<RestorableSwap>, SwapsFailure>> restorableSwaps() async {
    switch (await SwapViewFilter.open(_views)) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: final view):
        final restored = await RestoreSwapsUsecase(
          _engine.recovery,
          store,
          _engine,
        ).execute(view: view);
        return switch (await _stillOpen(view)) {
          Ok() => restored.map((entries) {
            for (final entry in entries) {
              if (entry.isRescuable) _rescueViews[entry.swap] = view;
            }
            return entries;
          }),
          Err(:final failure) => Err(failure),
        };
    }
  }

  /// Checks ongoing dependencies of the supplied view across stored networks.
  Future<CustodyHold> viewDeletionHold(
    OrderSwaps orders,
    Set<String> visibleWalletIds,
    Set<String> departingWalletIds,
  ) => _deletionHold(orders, visibleWalletIds, departingWalletIds);

  /// Installation-wide dependencies, used only by deferred physical deletion.
  Future<CustodyHold> installationDeletionHold(
    OrderSwaps orders,
    Set<String> walletIds,
  ) => _deletionHold(orders, null, walletIds);

  Future<CustodyHold> _deletionHold(
    OrderSwaps orders,
    Set<String>? visibleWalletIds,
    Set<String> departingWalletIds,
  ) => viewWalletDependencies(
    [
      for (final environment in [
        NetworkEnv.mainnet,
        NetworkEnv.testnet,
        NetworkEnv.regtest,
      ])
        SwapStoreImpl(storage: _storage, environment: environment),
    ],
    orders,
    visibleWalletIds,
    departingWalletIds,
  );

  /// Opens an engine over databases already admitted by the storage owner.
  /// The caller retains the databases' lifetime and starts foreground work
  /// only once all other application services are ready.
  @useResult
  static Future<Result<Swaps, SwapsFailure>> open({
    required BoltzSwapsDatabase database,
    required SwapsViewScope views,
    required Secrets secrets,
    required Preferences preferences,
    required ElectrumServersPort electrum,
    required WalletConnectionPort connections,
    required Fees fees,
    required Future<List<SwapWalletInfo>> Function(NetworkEnv) wallets,
    required Future<Fingerprint?> Function(NetworkEnv)
    defaultBitcoinFingerprint,
    required NewAddressFor newAddressFor,
    required NewAddressFor recoveryAddressFor,
    required Future<SwapWalletTx?> Function(String, {required String walletId})
    walletTx,
    required Future<List<SwapWalletTx>> Function(String, {bool sync}) walletTxs,
  }) async {
    final servers = SwapServerSettingRepositoryImpl(
      secrets: secrets.swapKeychain,
    );
    final storage = SwapStorage(
      rows: DriftSwapRowStore(database),
      secrets: secrets.swapKeychain,
    );
    final keySource = SwapKeySource(secrets, defaultBitcoinFingerprint);
    final electrumRunner = SwapElectrumRunner(electrum);
    final lockup = SyncLockupChain(
      connections,
      settingsRepository: preferences,
    );

    Future<SwapEngineParts> build({required NetworkEnv environment}) async {
      final bitcoin = BitcoinNetwork.fromName(environment.name);
      if (!NetworkCapabilities.supports(bitcoin, NetworkCapability.swaps)) {
        throw const SwapsUnsupportedNetworkFailure();
      }
      if (environment == NetworkEnv.regtest &&
          !RegtestHostProfile.isConfigured) {
        throw const SwapsUnsupportedNetworkFailure();
      }
      final profile = RegtestBoltzProfile.forNetwork(environment);
      final isTestnet = environment == NetworkEnv.testnet;
      final String url;
      SwapServerCredentials? credentials;
      if (profile == null) {
        final server = (await servers.fetch(isTestnet: isTestnet))
            .forEnvironment(isTestnet: isTestnet);
        url = server.host;
        credentials = server.credentials;
      } else {
        url = profile.api.toString();
      }
      return (
        store: SwapStoreImpl(storage: storage, environment: environment),
        boltz: BoltzSwapRepository.connect(
          url: url,
          credentials: credentials,
          storage: storage,
          environment: environment,
          webSocketUrl: profile?.webSocket.toString(),
          bitcoinExplorerUrl: profile?.bitcoinExplorer.toString(),
          liquidExplorerUrl: profile?.liquidExplorer.toString(),
          electrum: electrumRunner,
          lockupChain: lockup,
          newAddressFor: newAddressFor,
          recoveryAddressFor: recoveryAddressFor,
          walletTx: walletTx,
          walletTxs: walletTxs,
          fastestFee:
              ({
                required txSize,
                required isLiquid,
                required environment,
              }) async {
                final Network network = isLiquid
                    ? LiquidNetwork.fromName(environment.name)
                    : BitcoinNetwork.fromName(environment.name);
                return switch (await fees.estimate(network)) {
                  Ok(:final value) =>
                    value.toAbsolute(txSize).fastest.value.toInt(),
                  Err() => throw SwapsException('Fee estimation unavailable'),
                };
              },
          wallets: ({required environment}) => wallets(environment),
          swapMasterKeySource: keySource.swapMasterKey,
          keyViews: views,
        ),
      );
    }

    swapsLog = const BullSwapsLog();
    try {
      final engine = SwitchableSwapEngine(
        await build(environment: await readSwapEnvironment(preferences)),
      );
      final watcher = SwapWatcher(
        store: engine,
        resolvers: {SwapProvider.boltz: engine},
        providerUpdates: [engine.providerUpdates],
      );
      final switcher = SwapEngineSwitcher(
        settingsRepository: preferences,
        engine: engine,
        swapWatcher: watcher,
        build: build,
      );
      return Ok(
        Swaps._(
          SwapServerControl(
            settingsRepository: preferences,
            swapServerSettingRepository: servers,
            swapEngineSwitcher: switcher,
            swapStore: engine,
          ),
          AutoSwapSettingsRepositoryImpl(database),
          StoredSwapRouting(SwapRouteSettingRepositoryImpl(), preferences),
          engine,
          switcher,
          storage,
          watcher,
          views,
        ),
      );
    } on SwapsFailure catch (failure) {
      return Err(failure);
    } on Exception catch (error) {
      return Err(SwapsStorageFailure(error.runtimeType.toString()));
    }
  }

  @useResult
  Future<Result<Swap, SwapsFailure>> retry({required Swap swap}) =>
      RetrySwapUsecase(_watcher, store, _views).execute(swap: swap);

  @useResult
  Future<Result<void, SwapsFailure>> refresh() async {
    final SwapViewFilter view;
    switch (await SwapViewFilter.open(_views)) {
      case Ok(:final value):
        view = value;
      case Err(:final failure):
        return Err(failure);
    }
    final List<Swap> ongoing;
    switch (await _engine.ongoing()) {
      case Ok(:final value):
        ongoing = value;
      case Err(:final failure):
        return Err(failure);
    }
    switch (await view.visible(ongoing)) {
      case Ok(:final value):
        await _watcher.refreshVisible(value, view);
        return _stillOpen(view);
      case Err(:final failure):
        return Err(failure);
    }
  }

  @override
  Future<SwapRoute> resolveRoute() => _routing.resolveRoute();

  @override
  @useResult
  Future<Result<SwapRouteSettings, SwapsFailure>> readRouteSettings() =>
      _routing.readRouteSettings();

  @override
  @useResult
  Future<Result<void, SwapsFailure>> setExchangeFallbackEnabled(bool enabled) =>
      _routing.setExchangeFallbackEnabled(enabled);

  @override
  @useResult
  Future<Result<void, SwapsFailure>> setRouteOverride(
    SwapRouteOverride override,
  ) => _routing.setRouteOverride(override);

  @override
  @useResult
  Future<Result<({SwapServer server, NetworkEnv environment}), SwapsFailure>>
  readServer() => _servers.readServer();

  @override
  @useResult
  Future<Result<SwapServer, SwapsFailure>> setServer(
    String input, {
    SwapServerCredentials? credentials,
  }) => _servers.setServer(input, credentials: credentials);

  @override
  @useResult
  Future<Result<AutoSwap, SwapsFailure>> readAutoSwap({
    required LiquidNetwork network,
  }) async {
    final SwapViewFilter view;
    switch (await SwapViewFilter.open(_views)) {
      case Ok(:final value):
        view = value;
      case Err(:final failure):
        return Err(failure);
    }
    final AutoSwap settings;
    switch (await _autoSwap.getAutoSwapParams(network, view: view.viewId)) {
      case Ok(:final value):
        settings = value;
      case Err(:final failure):
        return Err(failure);
    }
    var shown = settings;
    if (settings.recipientWalletId case final recipient?) {
      // A recipient the view no longer holds is shown as unset, never named.
      switch (await view.holds(recipient)) {
        case Ok(value: true):
          break;
        case Ok():
          shown = settings.copyWith(recipientWalletId: null);
        case Err(:final failure):
          return Err(failure);
      }
    }
    // The settings belong to the view captured above: delivered only while
    // that view is still the open one.
    return (await _stillOpen(view)).map((_) => shown);
  }

  /// Whether [view], captured at the start of an operation, is still the
  /// open view; a switch since then refuses the operation.
  Future<Result<void, SwapsFailure>> _stillOpen(SwapViewFilter view) async =>
      switch (await _views.current()) {
        Ok(:final value) when view.isCurrent && value.id == view.viewId =>
          const Ok(null),
        Ok() => const Err(SwapsStorageFailure('the open view changed')),
        Err(:final failure) => Err(failure),
      };

  @override
  @useResult
  Future<Result<void, SwapsFailure>> saveAutoSwap(
    AutoSwap settings, {
    required LiquidNetwork network,
  }) async {
    if (settings.violation != null) {
      return const Err(SwapsInvalidAutoSwapSettingsFailure());
    }
    final SwapViewFilter view;
    switch (await SwapViewFilter.open(_views)) {
      case Ok(:final value):
        view = value;
      case Err(:final failure):
        return Err(failure);
    }
    if (settings.recipientWalletId case final recipient?) {
      switch (await view.holds(recipient)) {
        case Ok(value: true):
          break;
        case Ok():
          return const Err(SwapsInvalidAutoSwapSettingsFailure());
        case Err(:final failure):
          return Err(failure);
      }
    }
    // A save started in one view never lands after another view opened.
    if (await _stillOpen(view) case Err(:final failure)) return Err(failure);
    return _autoSwap.updateAutoSwapParams(network, settings, view: view.viewId);
  }
}

/// Lifecycle operations for the composition root, exported through setup.dart.
extension SwapSettlement on Swaps {
  SwapStartup get startup => SwapStartup(LogSwapCensusUsecase(store), _watcher);

  void startSettlement() {
    _switcher.start();
    unawaited(_watcher.start());
  }

  Future<void> close() => _closing ??= _switcher.dispose();
}

/// Restricts foreground lockup receipts to the captured wallet view.
final class _SwapResolver implements SwapLockupRecorder {
  final SwitchableSwapEngine _delegate;
  final SwapsViewScope _views;

  final SwapWatcher _watcher;

  const _SwapResolver(this._delegate, this._views, this._watcher);

  Future<Result<T, SwapsFailure>> _inView<T>(
    Future<Result<T, SwapsFailure>> Function(SwapViewFilter view) command,
  ) async {
    switch (await SwapViewFilter.open(_views)) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: final view):
        final result = await command(view);
        return view.isCurrent
            ? result
            : const Err(SwapsStorageFailure('Wallet view changed'));
    }
  }

  @override
  Future<Result<Swap, SwapsFailure>> recordPendingLockup({
    required String swapId,
    required String signedTx,
  }) => _inView(
    (view) => _delegate.recordPendingLockup(
      swapId: swapId,
      signedTx: signedTx,
      view: view,
    ),
  );

  @override
  Future<Result<void, SwapsFailure>> dropPendingLockup(String swapId) =>
      _inView((view) => _delegate.dropPendingLockup(swapId, view: view));

  @override
  Future<Result<Swap, SwapsFailure>> recordLockup({
    required String swapId,
    required String txid,
    int? lockupFeeSat,
  }) async {
    final recorded = await _inView(
      (view) => _delegate.recordLockup(
        swapId: swapId,
        txid: txid,
        lockupFeeSat: lockupFeeSat,
        view: view,
      ),
    );
    if (recorded case Ok(:final value)) {
      _watcher.ensureRunning();
      unawaited(_watcher.processSwap(value));
    }
    return recorded;
  }
}

/// Exposes the Boltz operations through their own capability.
final class _BoltzSwaps implements BoltzSwaps {
  final SwitchableSwapEngine _delegate;

  final SwapWatcher _watcher;

  final SwapsViewScope _views;

  const _BoltzSwaps(this._delegate, this._watcher, this._views);

  Future<Result<T, SwapsFailure>> _create<T extends Swap>(
    List<String> walletIds,
    Future<Result<T, SwapsFailure>> Function(bool Function()) create, {
    bool Function()? isCurrent,
  }) async {
    final SwapViewFilter view;
    switch (await SwapViewFilter.open(_views)) {
      case Ok(:final value):
        view = value;
      case Err(:final failure):
        return Err(failure);
    }
    for (final id in walletIds) {
      switch (await view.holds(id)) {
        case Ok(value: true):
          break;
        case Ok():
          return const Err(SwapsAuthorizationFailure());
        case Err(:final failure):
          return Err(failure);
      }
    }
    bool authorized() => view.isCurrent && (isCurrent?.call() ?? true);
    if (!authorized()) return const Err(SwapsAuthorizationFailure());
    final result = await create(authorized);
    if (result case Ok()) _watcher.ensureRunning();
    return authorized() ? result : const Err(SwapsAuthorizationFailure());
  }

  @override
  Future<Result<(SwapLimits, SwapFees), SwapsFailure>> limitsAndFees(
    SwapType type,
  ) => _delegate.limitsAndFees(type);

  @override
  Future<Result<void, SwapsFailure>> checkServer() => _delegate.checkServer();

  @override
  Future<Result<LnSendSwap, SwapsFailure>> createBitcoinToLightningSwap({
    required String walletId,
    required String invoice,
  }) => _create(
    [walletId],
    (current) => _delegate.createBitcoinToLightningSwap(
      walletId: walletId,
      invoice: invoice,
      isCurrent: current,
    ),
  );

  @override
  Future<Result<LnSendSwap, SwapsFailure>> createLiquidToLightningSwap({
    required String walletId,
    required String invoice,
  }) => _create(
    [walletId],
    (current) => _delegate.createLiquidToLightningSwap(
      walletId: walletId,
      invoice: invoice,
      isCurrent: current,
    ),
  );

  @override
  Future<Result<LnReceiveSwap, SwapsFailure>> createLightningToBitcoinSwap({
    required String walletId,
    required int amountSat,
    String? description,
  }) => _create(
    [walletId],
    (current) => _delegate.createLightningToBitcoinSwap(
      walletId: walletId,
      amountSat: amountSat,
      description: description,
      isCurrent: current,
    ),
  );

  @override
  Future<Result<LnReceiveSwap, SwapsFailure>> createLightningToLiquidSwap({
    required String walletId,
    required int amountSat,
    String? description,
  }) => _create(
    [walletId],
    (current) => _delegate.createLightningToLiquidSwap(
      walletId: walletId,
      amountSat: amountSat,
      description: description,
      isCurrent: current,
    ),
  );

  @override
  Future<Result<ChainSwap, SwapsFailure>> createBitcoinToLiquidSwap({
    required String sendWalletId,
    required int amountSat,
    required ChainSwapDestination destination,
  }) => _create(
    [sendWalletId, if (destination case ToWallet(:final walletId)) walletId],
    (current) => _delegate.createBitcoinToLiquidSwap(
      sendWalletId: sendWalletId,
      amountSat: amountSat,
      destination: destination,
      isCurrent: current,
    ),
  );

  @override
  Future<Result<ChainSwap, SwapsFailure>> createLiquidToBitcoinSwap({
    required String sendWalletId,
    required int amountSat,
    required ChainSwapDestination destination,
    bool Function()? isCurrent,
  }) => _create(
    [sendWalletId, if (destination case ToWallet(:final walletId)) walletId],
    (current) => _delegate.createLiquidToBitcoinSwap(
      sendWalletId: sendWalletId,
      amountSat: amountSat,
      destination: destination,
      isCurrent: current,
    ),
    isCurrent: isCurrent,
  );

  @override
  Future<Result<SwapMasterKeyInfo?, SwapsFailure>> masterKeyInfo() =>
      _delegate.masterKeyInfo();

  @override
  Widget masterKeyView({
    required SwapMasterKeyInfo key,
    required TextStyle style,
    required Widget failure,
  }) => _delegate.masterKeyView(key: key, style: style, failure: failure);

  @override
  Future<Result<void, SwapsFailure>> deleteMasterKey(SwapMasterKeyInfo key) =>
      _delegate.deleteMasterKey(key);
}
