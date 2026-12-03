import 'dart:async';

import 'package:address_view/address_view.dart';
import 'package:electrum/setup.dart';
import 'package:fees/fees.dart';
import 'package:get_it/get_it.dart';
import 'package:preferences/preferences.dart' as settings;
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart' show SecretsInventory, SessionToken;
import 'package:swaps/setup.dart' show SwapsView, SwapsViewScope;
import 'package:swaps/swaps.dart';
import 'package:sync/inventory.dart';
import 'package:sync/sync.dart';
import 'package:sync/write.dart' show WalletNativeRuntime;

/// Opens the Boltz engine over the authorized inventory and registers the
/// engine capabilities still resolved through the service locator.
class SwapEngineSetup {
  static Future<Result<void, SwapsFailure>> open(
    GetIt locator, {
    required SecretsInventory inventory,
  }) async {
    final recovery = _SwapRecoveryWallets(
      SecretsWalletCatalog.recovery(inventory),
      () => locator<WalletNativeRuntime>(),
    );
    final opened = await Swaps.open(
      database: locator<BoltzSwapsDatabase>(),
      views: _ForegroundSwapsViewScope(inventory),
      secrets: locator<Secrets>(),
      preferences: locator<settings.Preferences>(),
      electrum: locator<ElectrumServersPort>(),
      connections: locator<WalletConnectionPort>(),
      fees: locator<Fees>(),
      wallets: (environment) async => [
        for (final wallet in await _wallets(inventory, environment))
          SwapWalletInfo(
            id: wallet.id,
            isLiquid: wallet.network is LiquidNetwork,
            isDefault: wallet.isDefault,
            fingerprint: wallet.masterFingerprint?.hex ?? '',
          ),
      ],
      defaultBitcoinFingerprint: (environment) async {
        final defaults = (await _wallets(inventory, environment)).where(
          (wallet) => wallet.isDefault && wallet.network is BitcoinNetwork,
        );
        return defaults.firstOrNull?.masterFingerprint;
      },
      newAddressFor: (id) async => switch (await locator<AddressView>()
          .receiveAddress(walletId: id, advance: true)) {
        Ok(:final value) => Ok(value.address),
        Err(failure: AddressViewWriterBusyFailure()) => const Err(
          SwapsBusyFailure(),
        ),
        Err() => const Err(
          SwapsUnexpectedFailure('Receive address unavailable'),
        ),
      },
      recoveryAddressFor: recovery.newAddress,
      walletTx: recovery.transaction,
      walletTxs: recovery.history,
    );
    switch (opened) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: final engine):
        locator.registerSingleton(engine, dispose: (value) => value.close());
        locator.registerSingleton<SwapServerSettings>(engine);
        locator.registerSingleton<SwapRouting>(engine);
        locator.registerSingleton<AutoSwapSettings>(engine);
        locator.registerSingleton<SwapStore>(engine.store);
        locator.registerSingleton<SwapLockupRecorder>(engine.resolver);
        locator.registerSingleton<BoltzSwaps>(engine.boltz);
        locator.registerSingleton<SwapWatcher>(engine.watcher);
        _registerUsecases(locator);
        return const Ok(null);
    }
  }

  /// Readable accounts of [environment]; an unreadable row is skipped as the
  /// legacy catalogue did, an unavailable inventory refuses the read.
  static Future<List<WalletRegistration>> _wallets(
    WalletInventory inventory,
    NetworkEnv environment,
  ) async {
    final bitcoin = BitcoinNetwork.tryFromName(environment.name);
    final liquid = LiquidNetwork.tryFromName(environment.name);
    if (bitcoin == null || liquid == null) return const [];
    final wallets = <WalletRegistration>[];
    for (final network in <Network>[bitcoin, liquid]) {
      switch (await inventory.walletsForNetwork(network)) {
        case Ok(:final value):
          wallets.addAll(value.wallets);
        case Err(:final failure):
          throw SwapsException('wallets read failed: ${failure.runtimeType}');
      }
    }
    return wallets;
  }

  /// The installation owns settlement, even before a foreground unlock.
  static void startSettlement(GetIt locator) {
    final engine = locator<Swaps>()..followEnvironment();
    unawaited(engine.watcher.start());
  }

  static void _registerUsecases(GetIt locator) {
    locator.registerFactory<GetSwapUsecase>(
      () => GetSwapUsecase(locator<SwapStore>()),
    );
    locator.registerFactory<GetSwapsUsecase>(
      () => GetSwapsUsecase(locator<SwapStore>()),
    );
    locator.registerFactory<WatchSwapUsecase>(
      () => WatchSwapUsecase(locator<SwapStore>()),
    );
    locator.registerFactory<RetrySwapUsecase>(
      () => RetrySwapUsecase(locator<SwapWatcher>(), locator<SwapStore>()),
    );
    locator.registerFactory<RetryOngoingSwapsUsecase>(
      () => RetryOngoingSwapsUsecase(locator<SwapWatcher>()),
    );
    locator.registerFactory<CreateBitcoinToLightningSwapUsecase>(
      () => CreateBitcoinToLightningSwapUsecase(
        locator<BoltzSwaps>(),
        locator<SwapWatcher>(),
      ),
    );
    locator.registerFactory<CreateLiquidToLightningSwapUsecase>(
      () => CreateLiquidToLightningSwapUsecase(
        locator<BoltzSwaps>(),
        locator<SwapWatcher>(),
      ),
    );
    locator.registerFactory<CreateLightningToBitcoinSwapUsecase>(
      () => CreateLightningToBitcoinSwapUsecase(
        locator<BoltzSwaps>(),
        locator<SwapWatcher>(),
      ),
    );
    locator.registerFactory<CreateLightningToLiquidSwapUsecase>(
      () => CreateLightningToLiquidSwapUsecase(
        locator<BoltzSwaps>(),
        locator<SwapWatcher>(),
      ),
    );
    locator.registerFactory<CreateBitcoinToLiquidSwapUsecase>(
      () => CreateBitcoinToLiquidSwapUsecase(
        locator<BoltzSwaps>(),
        locator<SwapWatcher>(),
      ),
    );
    locator.registerFactory<CreateLiquidToBitcoinSwapUsecase>(
      () => CreateLiquidToBitcoinSwapUsecase(
        locator<BoltzSwaps>(),
        locator<SwapWatcher>(),
      ),
    );
    locator.registerFactory<GetSwapLimitsAndFeesUsecase>(
      () => GetSwapLimitsAndFeesUsecase(locator<BoltzSwaps>()),
    );
    locator.registerFactory<RecordSwapLockupUsecase>(
      () => RecordSwapLockupUsecase(
        locator<SwapLockupRecorder>(),
        locator<SwapWatcher>(),
      ),
    );
    locator.registerFactory<RecordPendingSwapLockupUsecase>(
      () => RecordPendingSwapLockupUsecase(locator<SwapLockupRecorder>()),
    );
    locator.registerFactory<DropPendingSwapLockupUsecase>(
      () => DropPendingSwapLockupUsecase(locator<SwapLockupRecorder>()),
    );
    locator.registerFactory<SwapStartup>(
      () =>
          SwapStartup(locator<LogSwapCensusUsecase>(), locator<SwapWatcher>()),
    );
    locator.registerFactory<LogSwapCensusUsecase>(
      () => LogSwapCensusUsecase(locator<SwapStore>()),
    );
  }
}

final class _ForegroundSwapsViewScope implements SwapsViewScope {
  final SecretsInventory _inventory;

  const _ForegroundSwapsViewScope(this._inventory);

  @override
  Future<Result<SwapsView, SwapsFailure>> current() async {
    final token = _inventory.foregroundSession.capture();
    return token == null
        ? const Err(SwapsStorageFailure('No open wallet view'))
        : Ok(_ForegroundSwapsView(_inventory, token));
  }
}

final class _ForegroundSwapsView implements SwapsView {
  final SecretsInventory _inventory;
  final SessionToken _token;

  const _ForegroundSwapsView(this._inventory, this._token);

  @override
  String get id => _token.activeView;

  @override
  bool get isCurrent => _inventory.foregroundSession.isCurrent(_token);

  @override
  Future<Result<bool, SwapsFailure>> holdsWallet(String walletId) async {
    if (!isCurrent) {
      return const Err(SwapsStorageFailure('Wallet view changed'));
    }
    final wallet = await _inventory.readWallet(walletId);
    if (!isCurrent) {
      return const Err(SwapsStorageFailure('Wallet view changed'));
    }
    return switch (wallet) {
      Ok() => const Ok(true),
      Err(
        failure: WalletRegistrationNotFoundFailure() ||
            UnreadableWalletFailure(),
      ) =>
        const Ok(false),
      Err() => const Err(SwapsStorageFailure('Wallet inventory unavailable')),
    };
  }
}

/// The engine settles a stored swap against its exact wallet identities.
final class _SwapRecoveryWallets {
  final WalletCatalogPort _catalog;
  final WalletNativeRuntime Function() _runtime;

  const _SwapRecoveryWallets(this._catalog, this._runtime);

  Future<WalletKey?> _key(String walletId) async =>
      switch (await _catalog.list()) {
        Ok(:final value) =>
          value
              .where((descriptor) => descriptor.key.id == walletId)
              .firstOrNull
              ?.key,
        Err(:final failure) => throw SwapsException(
          'Recovery catalog unavailable: ${failure.logCode}',
        ),
      };

  Future<Result<String, SwapsFailure>> newAddress(String walletId) async {
    final key = await _key(walletId);
    if (key == null) {
      return const Err(SwapsUnexpectedFailure('Recovery wallet unavailable'));
    }
    return switch (await _runtime().issueRecoveryAddress(key, _catalog)) {
      Ok(:final value) => Ok(value),
      Err(failure: SyncBusyFailure()) => const Err(SwapsBusyFailure()),
      Err() => const Err(
        SwapsUnexpectedFailure('Recovery address unavailable'),
      ),
    };
  }

  Future<SwapWalletTx?> transaction(
    String txid, {
    required String walletId,
  }) async =>
      (await history(walletId)).where((tx) => tx.txId == txid).firstOrNull;

  Future<List<SwapWalletTx>> history(
    String walletId, {
    bool sync = false,
  }) async {
    final key = await _key(walletId);
    if (key == null) return const [];
    return switch (await _runtime().recoveryHistory(
      key,
      _catalog,
      sync: sync,
    )) {
      Ok(:final value) => value.map(_swapTransaction).toList(),
      Err(:final failure) => throw SwapsException(
        'Recovery history unavailable: ${failure.logCode}',
      ),
    };
  }

  static SwapWalletTx _swapTransaction(ChainTransaction tx) => switch (tx) {
    BitcoinTransaction() => SwapWalletTx(
      txId: tx.txid,
      isIncoming: tx.receivedSat > tx.sentSat,
      spendsTxIds: [for (final input in tx.inputs) input.previousOutput.txId],
    ),
    LiquidTransaction() => SwapWalletTx(
      txId: tx.txid,
      isIncoming: tx.kind == 'incoming',
      spendsTxIds: [for (final input in tx.inputs) input.outpoint.txId],
    ),
  };
}
