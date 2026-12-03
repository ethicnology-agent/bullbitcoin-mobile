import 'package:flutter/widgets.dart';
import 'package:swaps/src/data/models/swap_master_key_model.dart';
import 'package:swaps/src/data/swap_storage.dart';
import 'package:swaps/src/data/db/boltz_swaps_database.dart'
    show BoltzSwapsDatabase;
import 'package:swaps/src/data/db/drift_swap_row_store.dart'
    show DriftSwapRowStore;
import 'package:swaps/src/data/swap_store_impl.dart' show SwapStoreImpl;
import 'package:swaps/src/domain/swap_watcher.dart' show SwapWatcher;
import 'package:drift/drift.dart' show TableUpdate;
import 'package:drift/native.dart';
import 'package:electrum/electrum.dart' show ElectrumServerNetwork;
import 'package:electrum/setup.dart';
import 'package:fees/fees.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:preferences/preferences.dart' as settings;
import 'package:primitives/primitives.dart';
import 'package:rust_bindings/boltz.dart' as boltz;
import 'package:rust_bindings/testing.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:swaps/setup.dart'
    show SwapSettlement, SwapsView, SwapsViewScope;
import 'package:swaps/src/data/auto_swap_settings_repository_impl.dart'
    show freshInstallAutoSwap;
import 'package:swaps/src/switchable_swap_engine.dart'
    show SwitchableSwapEngine;
import 'package:swaps/swaps.dart' hide ElectrumConnection;
import 'package:swaps/testing.dart';
import 'package:sync/sync.dart';

import 'support/recovery_consumer.dart';

class _Preferences extends Mock implements settings.Preferences {}

class _Electrum extends Mock implements ElectrumServersPort {}

class _Chain extends Mock implements WalletConnectionPort {}

class _Fees extends Mock implements Fees {}

class _StopAfterKeyBinding extends Fake implements ElectrumServersPort {
  static const failure = SwapsNetworkFailure('test stops before Electrum');

  @override
  Future<T> runWithFallback<T>({
    required ElectrumServerNetwork network,
    required Future<T> Function(ElectrumConnection) operation,
    bool Function(Object error)? isTransient,
  }) async => throw failure;
}

class _RestoreApi extends Fake implements BullSdkApi {
  final restoredWith = <String>[];
  List<boltz.RestoredSwapSummary> summaries = const [];

  @override
  Future<boltz.ReverseFeesAndLimits> boltzApiFeesFeesReverse({
    required boltz.Fees that,
  }) async {
    final limits = boltz.SwapLimits(
      minimal: BigInt.one,
      maximal: BigInt.from(200000),
    );
    final fees = boltz.RevSwapFees(
      percentage: 0,
      minerFees: boltz.MinerFees(lockup: BigInt.zero, claim: BigInt.zero),
    );
    return boltz.ReverseFeesAndLimits(
      btcLimits: limits,
      lbtcLimits: limits,
      btcFees: fees,
      lbtcFees: fees,
    );
  }

  @override
  Future<List<boltz.RestoredSwapSummary>> boltzApiRestoreRestoreSwapSummaries({
    required boltz.SwapMasterKey swapMasterKey,
    required String boltzUrl,
  }) async {
    restoredWith.add(swapMasterKey.xpub);
    return summaries;
  }
}

final class _KnownLockupConnection implements WalletConnectionPort {
  @override
  Future<Result<T, SyncFailure>> run<T>({
    required Network network,
    required Future<Result<T, SyncFailure>> Function(WalletConnection)
    operation,
    required bool Function(SyncFailure) mayRetry,
  }) async => Ok(true as T);
}

/// Once armed, switches to view 'b' right after handing out the view open
/// at the start of the next operation.
final class _SwitchingScope implements SwapsViewScope {
  final FakeSwapsViewScope inner;
  bool armed = false;

  _SwitchingScope(this.inner);

  @override
  Future<Result<SwapsView, SwapsFailure>> current() async {
    final open = await inner.current();
    if (armed) {
      armed = false;
      inner
        ..id = 'b'
        ..wallets = {};
    }
    return open;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  var environment = settings.Environment.mainnet;

  Future<({Swaps swaps, BoltzSwapsDatabase database})> open(
    SwapsViewScope views, {
    List<SwapWalletInfo>? wallets,
    WalletConnectionPort? connections,
    ElectrumServersPort? electrum,
    Future<void> Function(SwapStorage)? seedStorage,
  }) async {
    SharedPreferences.setMockInitialValues({});
    FakeSecureStoragePlatform().install();
    final prefs = _Preferences();
    environment = settings.Environment.mainnet;
    when(prefs.fetch).thenAnswer(
      (_) async => Ok(
        settings.SettingsEntity(
          environment: environment,
          bitcoinUnit: BitcoinUnit.sats,
          currencyCode: 'CAD',
        ),
      ),
    );
    final database = BoltzSwapsDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final secrets = Secrets(
      authority: unlockedSessionAuthority(),
      scratchDirectory: () async => '/unused',
    );
    await seedStorage?.call(
      SwapStorage(
        rows: DriftSwapRowStore(database),
        secrets: secrets.swapKeychain,
      ),
    );
    final opened = await Swaps.open(
      database: database,
      views: views,
      preferences: prefs,
      secrets: secrets,
      electrum: electrum ?? _Electrum(),
      connections: connections ?? _Chain(),
      fees: _Fees(),
      wallets: (_) async =>
          wallets ?? (throw StateError('open must not read wallets')),
      defaultBitcoinFingerprint: (_) async =>
          throw StateError('open must not derive a key'),
      newAddressFor: (_) async => throw StateError('no address expected'),
      recoveryAddressFor: (_) async => const Err(SwapsBusyFailure()),
      walletTx: (_, {required walletId}) async => null,
      walletTxs: (_, {bool sync = false}) async => const [],
    );
    expect(opened, isA<Ok<Swaps, SwapsFailure>>());
    final swaps = (opened as Ok<Swaps, SwapsFailure>).value;
    addTearDown(swaps.close);
    return (swaps: swaps, database: database);
  }

  test('the consumer resolver cannot dispatch raw recovery', () async {
    final (:swaps, database: _) = await open(FakeSwapsViewScope());
    final (restore, rescue) = recoveryCommands(swaps);
    expect(restore, same(swaps));
    expect(rescue, same(swaps));
    final restored = RestoredSwap(
      environment: NetworkEnv.mainnet,
      id: 'hiddenswap01',
      kind: RestoredSwapKind.crossChain,
      status: SwapStatus.refundable,
      recoverable: true,
      amountSat: 100000,
      createdAt: DateTime(2026, 12),
      fromAsset: 'L-BTC',
      toAsset: 'BTC',
    );
    expect(() => rawRestore(swaps.resolver), throwsNoSuchMethodError);
    expect(() => rawRescue(swaps.resolver, restored), throwsNoSuchMethodError);
  });

  test('the consumer resolver exposes only lockup receipts', () async {
    final (:swaps, database: _) = await open(FakeSwapsViewScope());
    expect(swaps.resolver, isNot(isA<SwapStore>()));
    expect(swaps.resolver, isNot(isA<SwitchableSwapEngine>()));
    expect(() => rawUpdates(swaps.resolver), throwsNoSuchMethodError);
    final dynamic resolver = swaps.resolver;
    expect(() => resolver.resolve, throwsNoSuchMethodError);
    expect(() => resolver.resolveScriptPath, throwsNoSuchMethodError);
    expect(() => resolver.listen, throwsNoSuchMethodError);
    expect(() => resolver.reconcile, throwsNoSuchMethodError);
    expect(() => resolver.verifyCompletions, throwsNoSuchMethodError);
  });

  for (final command in ['record', 'drop', 'record pending']) {
    test(
      'the consumer cannot $command lockup data for a hidden swap',
      () async {
        final views = FakeSwapsViewScope(id: 'decoy', wallets: {'liquid'});
        final (:swaps, :database) = await open(views);
        final rows = DriftSwapRowStore(database);
        final stored = SwapModel.chain(
          id: 'crossview012',
          type: SwapType.liquidToBitcoin.name,
          status: SwapStatus.pending.name,
          network: LiquidNetwork.mainnet.persistenceCode,
          keyIndex: 0,
          creationTime: DateTime(2026, 12).millisecondsSinceEpoch,
          sendWalletId: 'liquid',
          receiveWalletId: 'hidden-bitcoin',
          paymentAddress: 'lq1lockup',
          paymentAmount: 100000,
          pendingLockupTx: 'signed-pset',
          pendingLockupTxid: 'pending-txid',
        );
        await rows.store(stored);
        final row = database.managers.swaps.filter(
          (fields) => fields.id(stored.id),
        );
        final before = await row.getSingle();

        Future<Result<Object?, SwapsFailure>> run(String id) async {
          return switch (command) {
            'record' => await swaps.resolver.recordLockup(
              swapId: id,
              txid: 'tx',
            ),
            'drop' => (await swaps.resolver.dropPendingLockup(
              id,
            )).map((_) => null),
            _ => await swaps.resolver.recordPendingLockup(
              swapId: id,
              signedTx: 'signed-pset',
            ),
          };
        }

        final hidden = await run(stored.id);
        expect(hidden, isA<Err<Object?, SwapsFailure>>());
        final unknown = await run('unknownswap1');
        expect(unknown, isA<Err<Object?, SwapsFailure>>());
        expect((hidden as Err).failure, same((unknown as Err).failure));
        expect(await row.getSingle(), before);

        views
          ..id = 'owner'
          ..wallets = {'liquid', 'hidden-bitcoin'};
        expect(await run(stored.id), isA<Ok<Object?, SwapsFailure>>());
      },
    );
  }

  test(
    'retry refuses the stored wallets even if the request names visible ones',
    () async {
      final views = FakeSwapsViewScope(wallets: {'liquid', 'visible-bitcoin'});
      final (:swaps, :database) = await open(views);
      final stored = SwapModel.chain(
        id: 'hiddenretry1',
        type: SwapType.liquidToBitcoin.name,
        status: SwapStatus.pending.name,
        network: LiquidNetwork.mainnet.persistenceCode,
        keyIndex: 0,
        creationTime: 0,
        sendWalletId: 'liquid',
        receiveWalletId: 'hidden-bitcoin',
        paymentAddress: 'lq1lockup',
        paymentAmount: 100000,
      );
      await DriftSwapRowStore(database).store(stored);
      final before = await database.managers.swaps.getSingle();
      Swap request(String id) => (stored as ChainSwapModel)
          .copyWith(id: id, receiveWalletId: "visible-bitcoin")
          .toEntity();

      final hidden = await swaps.retry(swap: request(stored.id));
      final unknown = await swaps.retry(swap: request('unknownretry'));
      expect(
        (hidden as Err).failure.runtimeType,
        (unknown as Err).failure.runtimeType,
      );
      expect(await swaps.refresh(), isA<Ok<void, SwapsFailure>>());
      expect(await database.managers.swaps.getSingle(), before);

      views.wallets = {'liquid', 'hidden-bitcoin'};
      expect(await swaps.retry(swap: request(stored.id)), isA<Ok>());
    },
  );

  test(
    'foreground refresh settles pending lockups only for visible swaps',
    () async {
      final (:swaps, :database) = await open(
        FakeSwapsViewScope(wallets: {'bitcoin', 'liquid'}),
        connections: _KnownLockupConnection(),
      );
      final rows = DriftSwapRowStore(database);
      final visible = SwapModel.chain(
        id: 'visiblefund1',
        type: SwapType.bitcoinToLiquid.name,
        status: SwapStatus.pending.name,
        network: BitcoinNetwork.mainnet.persistenceCode,
        keyIndex: 0,
        creationTime: 0,
        sendWalletId: 'bitcoin',
        receiveWalletId: 'liquid',
        paymentAddress: 'btc-lockup',
        paymentAmount: 100000,
        pendingLockupTx: 'signed-psbt',
        pendingLockupTxid: 'known-txid',
      ) as ChainSwapModel;
      final hidden = visible.copyWith(
        id: 'hiddenfund12',
        receiveWalletId: 'hidden-liquid',
      );
      await rows.store(visible);
      await rows.store(hidden);

      expect(await swaps.refresh(), isA<Ok<void, SwapsFailure>>());

      expect(
        (await rows.fetch(
          BitcoinNetwork.mainnet,
          visible.id,
        ))?.toEntity().sendTxId,
        'known-txid',
      );
      expect(
        (await rows.fetch(BitcoinNetwork.mainnet, hidden.id))?.toJson(),
        hidden.toJson(),
      );
    },
  );

  test('foreground refresh returns a swap read failure', () async {
    final (:swaps, :database) = await open(FakeSwapsViewScope());
    await database.customStatement('DROP TABLE swaps');

    final read = await swaps.store.ongoing();
    expect(read, isA<Err<List<Swap>, SwapsFailure>>());
    final refresh = await swaps.refresh();
    expect(
      refresh,
      isA<Err<void, SwapsFailure>>().having(
        (result) => result.failure.runtimeType,
        'failure type',
        (read as Err).failure.runtimeType,
      ),
    );
  });

  test('foreground refresh returns a view opening failure', () async {
    const failure = SwapsStorageFailure('view unavailable');
    final (:swaps, database: _) = await open(
      FakeSwapsViewScope(failure: failure),
    );

    expect((await swaps.refresh() as Err).failure, same(failure));
  });

  test('consumer handles cannot reach the settlement watcher', () async {
    final (:swaps, database: _) = await open(FakeSwapsViewScope());
    for (final handle in <Object>[
      swaps,
      swaps.store,
      swaps.resolver,
      swaps.boltz,
    ]) {
      expect(handle, isNot(isA<SwitchableSwapEngine>()));
      expect(handle, isNot(isA<SwapWatcher>()));
      expect(handle, isNot(isA<SwapStoreImpl>()));
      expect(() => (handle as dynamic).watcher, throwsNoSuchMethodError);
    }
  });

  test(
    'creation refuses every hidden wallet before consulting the provider',
    () async {
      final (:swaps, :database) = await open(
        FakeSwapsViewScope(wallets: {'visible'}),
      );
      final boltz = swaps.boltz;
      final commands = <Future<Result<Swap, SwapsFailure>> Function(String)>[
        (id) => boltz.createBitcoinToLightningSwap(
          walletId: id,
          invoice: 'invoice',
        ),
        (id) =>
            boltz.createLiquidToLightningSwap(walletId: id, invoice: 'invoice'),
        (id) =>
            boltz.createLightningToBitcoinSwap(walletId: id, amountSat: 100000),
        (id) =>
            boltz.createLightningToLiquidSwap(walletId: id, amountSat: 100000),
        (id) => boltz.createBitcoinToLiquidSwap(
          sendWalletId: id,
          amountSat: 100000,
          destination: const ToWallet('visible'),
        ),
        (id) => boltz.createLiquidToBitcoinSwap(
          sendWalletId: id,
          amountSat: 100000,
          destination: const ToWallet('visible'),
        ),
        (id) => boltz.createBitcoinToLiquidSwap(
          sendWalletId: 'visible',
          amountSat: 100000,
          destination: ToWallet(id),
        ),
        (id) => boltz.createLiquidToBitcoinSwap(
          sendWalletId: 'visible',
          amountSat: 100000,
          destination: ToWallet(id),
        ),
      ];
      for (final command in commands) {
        expect(
          await command('hidden'),
          isA<Err<Swap, SwapsFailure>>().having(
            (result) => result.failure,
            'failure',
            isA<SwapsAuthorizationFailure>(),
          ),
        );
        expect(
          await command('unknown'),
          isA<Err<Swap, SwapsFailure>>().having(
            (result) => result.failure,
            'failure',
            isA<SwapsAuthorizationFailure>(),
          ),
        );
      }
      expect(await database.managers.swaps.get(), isEmpty);
    },
  );

  const hiddenKey = SwapMasterKeyInfo(
    fingerprint: 'key-a',
    walletFingerprint: 'abcdef12',
    network: 'mainnet',
  );
  const unknownKey = SwapMasterKeyInfo(
    fingerprint: 'key-a',
    walletFingerprint: 'abcdef13',
    network: 'mainnet',
  );

  Future<Swaps> openWithKey(FakeSwapsViewScope views) async {
    final (:swaps, database: _) = await open(
      views,
      wallets: const [
        SwapWalletInfo(
          id: 'hidden-bitcoin',
          isLiquid: false,
          isDefault: true,
          fingerprint: 'abcdef12',
        ),
      ],
      seedStorage: (storage) => storage.storeSwapMasterKey(
        const SwapMasterKeyModel(
          xprv: '',
          xpub: '',
          mnemonic: 'private test value',
          network: 'mainnet',
          fingerprint: 'key-a',
        ),
        walletFingerprint: hiddenKey.walletFingerprint,
      ),
    );
    return swaps;
  }

  test(
    'a rescue amount query requires a restore issued in this session',
    () async {
      final api = _RestoreApi()
        ..summaries = [
          boltz.RestoredSwapSummary(
            id: 'restorable',
            kind: boltz.SwapType.chain,
            status: 'transaction.refunded',
            createdAt: BigInt.zero,
            from: 'L-BTC',
            to: 'BTC',
            amount: BigInt.from(100000),
            recoverable: true,
          ),
        ];
      BullSdk.initMock(api: api);
      addTearDown(BullSdk.dispose);
      final views = FakeSwapsViewScope(
        id: 'owner',
        wallets: {'hidden-bitcoin'},
      );
      final swaps = await openWithKey(views);
      final result = await swaps.restorableSwaps();
      final restored =
          (result as Ok<List<RestorableSwap>, SwapsFailure>).value.single.swap;
      expect(await swaps.rescueLockupAmounts(restored), isA<Ok>());
      views.id = 'other';
      expect(
        await swaps.rescueLockupAmounts(restored),
        isA<Err<RescueLockupAmounts, SwapsFailure>>().having(
          (result) => result.failure,
          'failure',
          isA<SwapsAuthorizationFailure>(),
        ),
      );
    },
  );

  test('restore refuses the hidden default rescue key', () async {
    final swaps = await openWithKey(FakeSwapsViewScope(wallets: {}));
    expect(
      await swaps.restorableSwaps(),
      isA<Err<List<RestorableSwap>, SwapsFailure>>().having(
        (result) => result.failure,
        'failure',
        isA<SwapsAuthorizationFailure>(),
      ),
    );
  });

  test(
    'restore sends the open view key while the engine is bound to another',
    () async {
      final api = _RestoreApi();
      BullSdk.initMock(api: api);
      addTearDown(BullSdk.dispose);
      final views = FakeSwapsViewScope(id: 'view-b', wallets: {'wallet-b'});
      final (:swaps, database: _) = await open(
        views,
        electrum: _StopAfterKeyBinding(),
        wallets: const [
          SwapWalletInfo(
            id: 'wallet-b',
            isLiquid: false,
            isDefault: true,
            fingerprint: 'abcdef13',
          ),
          SwapWalletInfo(
            id: 'wallet-a',
            isLiquid: false,
            isDefault: true,
            fingerprint: 'abcdef12',
          ),
        ],
        seedStorage: (storage) async {
          for (final (fingerprint, xpub) in [
            ('abcdef13', 'test-xpub-b'),
            ('abcdef12', 'test-xpub-a'),
          ]) {
            await storage.storeSwapMasterKey(
              SwapMasterKeyModel(
                xprv: '',
                xpub: xpub,
                mnemonic: '',
                network: 'mainnet',
                fingerprint: xpub,
              ),
              walletFingerprint: fingerprint,
            );
          }
        },
      );

      // Swap creation binds the engine to B before entering Electrum.
      expect(
        await swaps.boltz.createLightningToBitcoinSwap(
          walletId: 'wallet-b',
          amountSat: 100000,
        ),
        isA<Err<LnReceiveSwap, SwapsFailure>>().having(
          (result) => result.failure,
          'failure',
          same(_StopAfterKeyBinding.failure),
        ),
      );

      views
        ..id = 'view-a'
        ..wallets = {'wallet-a'};
      expect(
        await swaps.restorableSwaps(),
        isA<Ok<List<RestorableSwap>, SwapsFailure>>().having(
          (result) => result.value,
          'restorable swaps',
          isEmpty,
        ),
      );
      expect(api.restoredWith, ['test-xpub-a']);
    },
  );

  test(
    'metadata and deletion hide another wallet view’s stored rescue key',
    () async {
      final views = FakeSwapsViewScope(wallets: {});
      final swaps = await openWithKey(views);
      final hidden = await swaps.boltz.deleteMasterKey(hiddenKey);
      final unknown = await swaps.boltz.deleteMasterKey(unknownKey);
      expect(
        (hidden as Err).failure.runtimeType,
        (unknown as Err).failure.runtimeType,
      );
      expect((await swaps.boltz.masterKeyInfo() as Ok).value, isNull);
      views
        ..id = 'owner'
        ..wallets = {'hidden-bitcoin'};
      expect(
        (await swaps.boltz.masterKeyInfo() as Ok).value,
        isA<SwapMasterKeyInfo>(),
      );
      expect(await swaps.boltz.deleteMasterKey(hiddenKey), isA<Ok>());
    },
  );

  testWidgets('a confirmed hidden rescue key renders the missing-key widget', (
    tester,
  ) async {
    final swaps = await tester.runAsync(
      () => openWithKey(FakeSwapsViewScope(wallets: {})),
    );
    if (swaps == null) fail('Could not open swaps');
    const failure = SizedBox(key: ValueKey('missing key'));
    await tester.runAsync(() async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: swaps.boltz.masterKeyView(
            key: hiddenKey,
            style: const TextStyle(),
            failure: failure,
          ),
        ),
      );
      await pumpEventQueue();
    });
    await tester.pump();
    expect(find.byWidget(failure), findsOneWidget);
    expect(find.byType(ExcludeSemantics), findsNothing);
  });

  test('the consumer Boltz handle exposes only Boltz operations', () async {
    final (:swaps, database: _) = await open(FakeSwapsViewScope());
    expect(swaps.boltz, isNot(isA<SwapStore>()));
    expect(swaps.boltz, isNot(isA<SwitchableSwapEngine>()));
    expect(() => rawUpdates(swaps.boltz), throwsNoSuchMethodError);
  });

  test('open owns the historical autoswap rows', () async {
    final (:swaps, :database) = await open(FakeSwapsViewScope());

    const mainnet = AutoSwap(enabled: false, balanceThresholdSats: 110000);
    const testnet = AutoSwap(enabled: false, balanceThresholdSats: 210000);
    expect(
      await swaps.saveAutoSwap(mainnet, network: LiquidNetwork.mainnet),
      isA<Ok>(),
    );
    // The environment moves on between the writes. Neither call resolves it,
    // so no save can land on another network's row.
    environment = settings.Environment.testnet;
    expect(
      await swaps.saveAutoSwap(testnet, network: LiquidNetwork.testnet),
      isA<Ok>(),
    );
    expect(
      (await swaps.readAutoSwap(network: LiquidNetwork.testnet) as Ok).value,
      testnet,
    );

    // Regtest keeps settings of its own: disabled defaults until configured,
    // never another network's consent or recipient.
    environment = settings.Environment.regtest;
    expect(
      (await swaps.readAutoSwap(network: LiquidNetwork.regtest) as Ok).value,
      const AutoSwap(enabled: false),
    );
    const regtest = AutoSwap(enabled: false, balanceThresholdSats: 310000);
    expect(
      await swaps.saveAutoSwap(regtest, network: LiquidNetwork.regtest),
      isA<Ok>(),
    );
    expect(
      (await swaps.readAutoSwap(network: LiquidNetwork.regtest) as Ok).value,
      regtest,
    );
    // Every network still holds exactly what was written to it.
    expect(
      (await swaps.readAutoSwap(network: LiquidNetwork.mainnet) as Ok).value,
      mainnet,
    );
    expect(
      (await swaps.readAutoSwap(network: LiquidNetwork.testnet) as Ok).value,
      testnet,
    );
    final closing = swaps.close();
    expect(swaps.close(), same(closing));
    await closing;
    final _ = await database.select(database.autoSwap).get();
  });
  test(
    'the open view sees its swaps while the engine keeps them all',
    () async {
      final views = FakeSwapsViewScope(wallets: {'liquid'});
      final (:swaps, :database) = await open(views);
      await DriftSwapRowStore(database).store(
        SwapModel.chain(
          id: 'crossview012',
          type: SwapType.liquidToBitcoin.name,
          status: SwapStatus.pending.name,
          network: LiquidNetwork.mainnet.persistenceCode,
          keyIndex: 0,
          creationTime: DateTime(2026, 12).millisecondsSinceEpoch,
          sendWalletId: 'liquid',
          receiveWalletId: 'hidden-bitcoin',
          paymentAddress: 'lq1lockup',
          paymentAmount: 100000,
          sendTxid: 'lockup',
        ),
      );

      expect((await swaps.store.ongoing() as Ok).value, isEmpty);
      expect(await swaps.store.get('crossview012'), isA<Err>());
      final reads = <Result<Swap, SwapsFailure>>[];
      final subscription = swaps.store.watch('crossview012').listen(reads.add);
      addTearDown(subscription.cancel);
      await pumpEventQueue();
      final rows = DriftSwapRowStore(database);
      final stored = await rows.fetch(LiquidNetwork.mainnet, 'crossview012');
      if (stored == null) throw StateError('Hidden swap was not stored');
      await rows.store(stored.copyWith(status: SwapStatus.refundable.name));
      await pumpEventQueue();

      expect(reads, isEmpty);

      views.wallets = {'liquid', 'hidden-bitcoin'};
      expect(
        (await swaps.store.get('crossview012') as Ok).value.status,
        SwapStatus.refundable,
      );
    },
  );

  test(
    'a pending store read and an existing watch stay in their opening view',
    () async {
      final views = FakeSwapsViewScope(id: 'decoy', wallets: {});
      final (:swaps, :database) = await open(views);
      final rows = DriftSwapRowStore(database);
      final stored = SwapModel.chain(
        id: 'switchedread',
        type: SwapType.liquidToBitcoin.name,
        status: SwapStatus.pending.name,
        network: LiquidNetwork.mainnet.persistenceCode,
        keyIndex: 0,
        creationTime: 0,
        sendWalletId: 'hidden-liquid',
        receiveWalletId: 'hidden-bitcoin',
        paymentAddress: 'lq1lockup',
        paymentAmount: 100000,
        sendTxid: 'hidden-lockup',
      );
      await rows.store(stored);
      final reads = <Result<Swap, SwapsFailure>>[];
      final subscription = swaps.store.watch(stored.id).listen(reads.add);
      addTearDown(subscription.cancel);
      await pumpEventQueue();
      final ongoing = swaps.store.ongoing();
      final all = swaps.store.all();
      final byId = swaps.store.get(stored.id);
      final byTx = swaps.store.byTxId('hidden-lockup');
      views
        ..id = 'owner'
        ..wallets = {'hidden-liquid', 'hidden-bitcoin'};
      for (final result in await Future.wait([ongoing, all, byId, byTx])) {
        expect((result as Err).failure, isA<SwapsStorageFailure>());
      }
      await rows.store(stored.copyWith(status: SwapStatus.refundable.name));
      await pumpEventQueue();
      expect(reads.whereType<Ok>(), isEmpty);
      expect(await swaps.store.get(stored.id), isA<Ok>());
    },
  );

  test('a hidden swap still refuses a server change, generically', () async {
    final views = FakeSwapsViewScope(wallets: {'liquid'});
    final (:swaps, :database) = await open(views);
    await DriftSwapRowStore(database).store(
      SwapModel.chain(
        id: 'hiddenswap02',
        type: SwapType.liquidToBitcoin.name,
        status: SwapStatus.pending.name,
        network: LiquidNetwork.mainnet.persistenceCode,
        keyIndex: 0,
        creationTime: DateTime.now().millisecondsSinceEpoch,
        sendWalletId: 'hidden-liquid',
        receiveWalletId: 'hidden-bitcoin',
        paymentAddress: 'lq1lockup',
        paymentAmount: 100000,
        sendTxid: 'lockup',
      ),
    );
    expect((await swaps.store.ongoing() as Ok).value, isEmpty);

    // The same busy refusal an installation with a visible swap gets.
    expect(
      (await swaps.setServer('https://boltz.example.com/v2') as Err).failure,
      isA<SwapsBusyFailure>(),
    );
  });

  test(
    'rescue refuses hidden and unknown ids without a view-issued restore',
    () async {
      final views = FakeSwapsViewScope(wallets: {'liquid'});
      final (:swaps, :database) = await open(views);
      final rows = DriftSwapRowStore(database);
      final stored = SwapModel.chain(
        id: 'hiddenswap01',
        type: SwapType.liquidToBitcoin.name,
        status: SwapStatus.refundable.name,
        network: LiquidNetwork.mainnet.persistenceCode,
        keyIndex: 3,
        creationTime: DateTime(2026, 12).millisecondsSinceEpoch,
        sendWalletId: 'hidden-liquid',
        receiveWalletId: 'hidden-bitcoin',
        paymentAddress: 'lq1lockup',
        paymentAmount: 100000,
        sendTxid: 'lockup',
      );
      await rows.store(stored);

      Future<Result<void, SwapsFailure>> rescue(String id) => swaps.rescueSwap(
        restored: RestoredSwap(
          environment: NetworkEnv.mainnet,
          id: id,
          kind: RestoredSwapKind.crossChain,
          status: SwapStatus.refundable,
          recoverable: true,
          amountSat: 100000,
          createdAt: DateTime(2026, 12),
          fromAsset: 'L-BTC',
          toAsset: 'BTC',
        ),
        selectedWalletId: 'liquid',
      );

      final hidden = await rescue(stored.id);
      final unavailable = (hidden as Err).failure;
      expect(unavailable, isA<SwapsAuthorizationFailure>());
      expect((await rescue('unknownswap') as Err).failure, same(unavailable));
      expect(
        (await rows.fetch(LiquidNetwork.mainnet, 'hiddenswap01'))?.toJson(),
        stored.toJson(),
      );
      expect(await swaps.store.get('hiddenswap01'), isA<Err>());
    },
  );

  test('autoswap settings belong to the open view', () async {
    final views = FakeSwapsViewScope(id: 'a', wallets: {'btc-a'});
    final (:swaps, database: _) = await open(views);
    const mine = AutoSwap(
      enabled: false,
      balanceThresholdSats: 111111,
      recipientWalletId: 'btc-a',
    );
    expect(
      await swaps.saveAutoSwap(mine, network: LiquidNetwork.mainnet),
      isA<Ok>(),
    );

    views
      ..id = 'b'
      ..wallets = {'btc-b'};
    expect(
      (await swaps.readAutoSwap(network: LiquidNetwork.mainnet) as Ok).value,
      freshInstallAutoSwap,
    );
    expect(
      (await swaps.saveAutoSwap(
        mine.copyWith(balanceThresholdSats: 222222),
        network: LiquidNetwork.mainnet,
      ) as Err).failure,
      isA<SwapsInvalidAutoSwapSettingsFailure>(),
    );
    expect(
      await swaps.saveAutoSwap(
        mine.copyWith(recipientWalletId: 'btc-b'),
        network: LiquidNetwork.mainnet,
      ),
      isA<Ok>(),
    );

    views
      ..id = 'a'
      ..wallets = {'btc-a'};
    expect(
      (await swaps.readAutoSwap(network: LiquidNetwork.mainnet) as Ok).value,
      mine,
    );

    // A recipient the view no longer holds is never named.
    views.wallets = {};
    expect(
      (await swaps.readAutoSwap(network: LiquidNetwork.mainnet) as Ok).value,
      mine.copyWith(recipientWalletId: null),
    );

    views.failure = const SwapsStorageFailure();
    expect(
      (await swaps.readAutoSwap(network: LiquidNetwork.mainnet) as Err).failure,
      isA<SwapsStorageFailure>(),
    );
    expect(
      (await swaps.saveAutoSwap(
        const AutoSwap(enabled: false),
        network: LiquidNetwork.mainnet,
      ) as Err).failure,
      isA<SwapsStorageFailure>(),
    );
    views.failure = null;
    views.wallets = {'btc-a'};
    expect(
      (await swaps.readAutoSwap(network: LiquidNetwork.mainnet) as Ok).value,
      mine,
    );
  });

  test('an autoswap read is not delivered across a view switch', () async {
    final views = _SwitchingScope(FakeSwapsViewScope(id: 'a', wallets: {}));
    final (:swaps, database: _) = await open(views);
    const custom = AutoSwap(enabled: false, balanceThresholdSats: 123456);
    expect(
      await swaps.saveAutoSwap(custom, network: LiquidNetwork.mainnet),
      isA<Ok>(),
    );

    views.armed = true;
    final read = await swaps.readAutoSwap(network: LiquidNetwork.mainnet);

    expect((read as Err).failure, isA<SwapsStorageFailure>());
    // View 'b' then reads only its own (fresh) settings.
    expect(
      (await swaps.readAutoSwap(network: LiquidNetwork.mainnet) as Ok).value,
      freshInstallAutoSwap,
    );
  });

  test('an autoswap save never lands after another view opened', () async {
    final views = _SwitchingScope(FakeSwapsViewScope(id: 'a', wallets: {}));
    final (:swaps, database: _) = await open(views);
    const mine = AutoSwap(enabled: false, balanceThresholdSats: 123456);
    expect(
      await swaps.saveAutoSwap(mine, network: LiquidNetwork.mainnet),
      isA<Ok>(),
    );

    views.armed = true;
    final saved = await swaps.saveAutoSwap(
      mine.copyWith(balanceThresholdSats: 654321),
      network: LiquidNetwork.mainnet,
    );

    expect((saved as Err).failure, isA<SwapsStorageFailure>());
    views.inner
      ..id = 'a'
      ..wallets = {};
    expect(
      (await swaps.readAutoSwap(network: LiquidNetwork.mainnet) as Ok).value,
      mine,
    );
  });

  test('a storage error on a watch reaches subscribers as a failure', () async {
    final (:swaps, :database) = await open(FakeSwapsViewScope());
    final reads = <Result<Swap, SwapsFailure>>[];
    final errors = <Object>[];
    final subscription = swaps.store
        .watch('watchedswap1')
        .listen(reads.add, onError: errors.add);
    addTearDown(subscription.cancel);
    await pumpEventQueue();

    await database.customStatement('DROP TABLE swaps');
    database.notifyUpdates({const TableUpdate('swaps')});
    await pumpEventQueue();

    expect(errors, isEmpty);
    expect(reads, isNotEmpty);
    expect(reads.last, isA<Err<Swap, SwapsFailure>>());
  });

  test(
    'the rescue command refuses a wallet the open view does not hold',
    () async {
      final (:swaps, database: _) = await open(
        FakeSwapsViewScope(wallets: {'liquid'}),
      );

      final result = await swaps.rescueSwap(
        restored: RestoredSwap(
          environment: NetworkEnv.mainnet,
          id: 'notheld00001',
          kind: RestoredSwapKind.crossChain,
          status: SwapStatus.refundable,
          recoverable: true,
          amountSat: 100000,
          createdAt: DateTime(2026, 12),
          fromAsset: 'L-BTC',
          toAsset: 'BTC',
        ),
        selectedWalletId: 'hidden-liquid',
      );

      expect(result, isA<Err<void, SwapsFailure>>());
    },
  );
}
