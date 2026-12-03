import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:primitives/primitives.dart';
import 'package:swaps/setup.dart' show SwapsView, SwapsViewScope;
import 'package:swaps/src/data/boltz_api.dart';
import 'package:swaps/src/data/boltz_swap_repository.dart';
import 'package:swaps/src/data/db/boltz_swaps_database.dart';
import 'package:swaps/src/data/db/drift_swap_row_store.dart';
import 'package:rust_bindings/boltz.dart' as native;
import 'package:swaps/src/data/models/swap_master_key_model.dart';
import 'package:swaps/src/data/models/swap_model.dart';
import 'package:swaps/src/data/swap_storage.dart';
import 'package:swaps/src/data/swap_store_impl.dart';
import 'package:swaps/src/domain/swap_rescuer.dart';
import 'package:swaps/src/domain/swap_resolver.dart';
import 'package:swaps/src/domain/swap_store.dart';
import 'package:swaps/src/domain/swap_watcher.dart';
import 'package:swaps/src/domain/usecases/rescue_swap_usecase.dart';
import 'package:swaps/src/domain/usecases/restore_swaps_usecase.dart';
import 'package:swaps/src/domain/view_scoped_swap_store.dart';
import 'package:swaps/testing.dart';
import 'package:swaps/src/domain/entities/restored_swap.dart';
import 'package:swaps/src/domain/entities/swap.dart';
import 'package:swaps/src/domain/entities/swap_failure.dart';
import 'package:swaps/src/util.dart';

import 'support/real_swap_backends.dart';

class _Datasource extends Mock implements BoltzDatasource {}

class _NativeChainSwap extends Mock implements native.ChainSwap {}

class _Resolver extends Mock implements SwapResolver, SwapRescuer {}

class _Watcher extends Mock implements SwapWatcher {}

class _Views extends Mock implements SwapsViewScope {}

class _View extends Mock implements SwapsView {}

class _Store extends Mock implements SwapStore {}

const _id = 'storedswap01';

Future<Result<bool, SwapsFailure>> _holdsAll(String _) async => const Ok(true);

Future<Result<bool, SwapsFailure>> _confirmAll(Set<String> _) async =>
    const Ok(true);

RestoredSwap _restored() => RestoredSwap(
  environment: NetworkEnv.mainnet,
  id: _id,
  kind: RestoredSwapKind.crossChain,
  status: SwapStatus.claimable,
  recoverable: true,
  amountSat: 100000,
  createdAt: DateTime(2026, 12),
  fromAsset: 'L-BTC',
  toAsset: 'BTC',
);

SwapModel _chain({
  String status = 'pending',
  String? sendTxid = 'lockup',
  String? receiveTxid,
  String receiveWalletId = 'hidden-btc',
}) => SwapModel.chain(
  id: _id,
  type: SwapType.liquidToBitcoin.name,
  status: status,
  network: LiquidNetwork.mainnet.persistenceCode,
  keyIndex: 4,
  creationTime: DateTime(2026, 11).millisecondsSinceEpoch,
  sendWalletId: 'hidden-liquid',
  receiveWalletId: receiveWalletId,
  paymentAddress: 'lq1lockup',
  paymentAmount: 100000,
  sendTxid: sendTxid,
  receiveTxid: receiveTxid,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    registerFallbackValue(SwapType.liquidToBitcoin);
    registerFallbackValue(
      const ElectrumConnection(
        url: 'tcp://127.0.0.1:1',
        validateDomain: false,
        timeout: 1,
      ),
    );
    registerFallbackValue(NetworkEnv.mainnet);
    registerFallbackValue(_NativeChainSwap());
    registerFallbackValue(_chain().toEntity());
    registerFallbackValue(
      const SwapMasterKeyModel(
        xprv: 'x',
        xpub: 'x',
        network: 'mainnet',
        mnemonic: 'x',
        fingerprint: 'x',
      ),
    );
  });

  late BoltzSwapsDatabase database;
  late DriftSwapRowStore rows;
  late SwapStorage storage;
  late ReproKeychainBackend keychain;
  late _Datasource boltz;
  late BoltzSwapRepository repository;
  var walletReads = 0;
  var addressRequests = 0;
  var wallets = <SwapWalletInfo>[];

  setUp(() {
    database = BoltzSwapsDatabase(NativeDatabase.memory());
    rows = DriftSwapRowStore(database);
    storage = SwapStorage(
      rows: rows,
      secrets: (keychain = ReproKeychainBackend()).capability,
    );
    boltz = _Datasource();
    when(() => boltz.environment).thenReturn(NetworkEnv.mainnet);
    when(() => boltz.storage).thenReturn(storage);
    when(() => boltz.subscribeToSwaps(any())).thenAnswer((_) {});
    when(() => boltz.reconcileSwaps(any())).thenAnswer((_) async {});
    walletReads = 0;
    addressRequests = 0;
    wallets = const [
      SwapWalletInfo(
        id: 'open-btc',
        isLiquid: false,
        isDefault: true,
        fingerprint: 'f00dbabe',
      ),
      SwapWalletInfo(id: 'open-liquid', isLiquid: true, isDefault: true),
    ];
    when(
      () => boltz.swapMasterKeyReady(
        walletFingerprint: any(named: 'walletFingerprint'),
        environment: any(named: 'environment'),
      ),
    ).thenAnswer((_) async => true);
    when(() => boltz.getSwapMasterKey(environment: any(named: 'environment')))
        .thenAnswer(
          (_) async => const SwapMasterKeyModel(
            xprv: 'xprv',
            xpub: 'xpub',
            network: 'mainnet',
            mnemonic: 'ab cd',
            fingerprint: 'cafe0001',
          ),
        );
    when(() => boltz.chainSwapUserLockupTxid(any()))
        .thenAnswer((_) async => 'lockup');
    when(() => boltz.getSwapFees(any())).thenThrow(StateError('no fees'));
    repository = BoltzSwapRepository(
      boltz: boltz,
      environment: NetworkEnv.mainnet,
      electrum: ReproElectrumBackend(),
      lockupChain: ReproChainBackend(),
      newAddressFor: (_) async {
        addressRequests++;
        return const Err(SwapsUnexpectedFailure('no address in this test'));
      },
      walletTx: (_, {required walletId}) async => null,
      walletTxs: (_, {bool sync = false}) async => const [],
      fastestFee: ({
        required txSize,
        required isLiquid,
        required environment,
      }) async => 1,
      wallets: ({required environment}) async {
        walletReads++;
        return wallets;
      },
      swapMasterKeySource: ({required environment}) async =>
          throw StateError('no key expected'),
    );
  });

  tearDown(() => database.close());

  Future<List<Map<String, Object?>>> rawRows() async => [
    for (final row in await database.customSelect('SELECT * FROM swaps').get())
      row.data,
  ];

  test('an unreadable stored row is never replaced', () async {
    // A row whose wallet link cannot be read maps to no swap at all.
    await database.customStatement(
      'INSERT INTO swaps (id, type, direction, status, network, key_index, '
      'creation_time, invoice) VALUES (?, ?, ?, ?, ?, 0, 1, ?)',
      [
        _id,
        SwapType.lightningToLiquid.name,
        'receive',
        'pending',
        LiquidNetwork.mainnet.persistenceCode,
        'lnbc1',
      ],
    );
    expect(await rows.fetch(LiquidNetwork.mainnet, _id), isNull);
    final before = await rawRows();

    final result = await repository.rescue(
      _restored(),
      walletId: 'open-btc',
      holds: _holdsAll,
      confirm: _confirmAll,
    );

    expect(result, isA<Ok<Swap?, SwapsFailure>>());
    expect((result as Ok<Swap?, SwapsFailure>).value, isNull);
    expect(await rawRows(), before);
    expect(walletReads, 0);
  });

  test(
    'rescues a stored claim without rewriting its row or recovery blob',
    () async {
      const network = LiquidNetwork.mainnet;
      const blob = '{"keys":"original"}';
      await rows.store(_chain(status: 'claimable'));
      await storage.storeSwapBlob(network, _id, blob);
      final before = await rawRows();

      Future<String> claimBlob() =>
          storage.readClaimBlob(network, _id, onLoad: (value) => value);

      Future<Result<Swap?, SwapsFailure>> rescue(
        int amount,
        RescueConfirmation confirm,
      ) => repository.rescue(
        _restored(),
        walletId: 'open-btc',
        holds: _holdsAll,
        confirm: confirm,
        confirmedLockupSat: amount,
      );

      expect(await rescue(95000, (_) async => const Ok(false)), isA<Ok>());
      expect(await claimBlob(), blob);
      expect(
        await rescue(98000, (wallets) async {
          expect(wallets, {'hidden-liquid', 'hidden-btc'});
          return const Ok(true);
        }),
        isA<Ok>(),
      );
      expect(await rescue(97000, _confirmAll), isA<Ok>());

      expect(await rawRows(), before);
      expect(await storage.storedSwapBlob(network, _id), blob);
      final data = jsonDecode(await claimBlob()) as Map<String, dynamic>;
      expect(data, {'keys': 'original', 'expected_onchain_amount': 98000});
    },
  );

  void stubRebuiltChainBlob(Future<String> Function() serialize) {
    final scanned = _NativeChainSwap();
    when(() => scanned.id).thenReturn(_id);
    when(() => scanned.direction)
        .thenReturn(native.ChainSwapDirection.lbtcToBtc);
    when(() => scanned.scriptAddress).thenReturn('lq1lockup');
    when(() => scanned.outAmount).thenReturn(BigInt.from(100000));
    when(() => scanned.refundIndex).thenReturn(BigInt.from(4));
    when(scanned.toJson).thenAnswer((_) => serialize());
    when(
      () => boltz.restoreChainSwaps(
        swapMasterKey: any(named: 'swapMasterKey'),
        btcElectrumUrl: any(named: 'btcElectrumUrl'),
        lbtcElectrumUrl: any(named: 'lbtcElectrumUrl'),
      ),
    ).thenAnswer(
      (_) async =>
          native.RestoredChainSwaps(swaps: [scanned], skipped: const []),
    );
  }

  test('rescues an orphaned blob with the confirmed claim amount', () async {
    const network = LiquidNetwork.mainnet;
    const blob = '{ "keys": "original" }';
    await storage.storeSwapBlob(network, _id, blob);
    expect(await rawRows(), isEmpty);
    stubRebuiltChainBlob(() async => '{"keys":"rebuilt"}');

    final result = await repository.rescue(
      _restored(),
      walletId: 'open-btc',
      holds: _holdsAll,
      confirm: _confirmAll,
      confirmedLockupSat: 98000,
    );

    expect(result, isA<Ok<Swap?, SwapsFailure>>());
    expect(await rows.fetch(network, _id), isA<ChainSwapModel>());
    expect(await storage.storedSwapBlob(network, _id), blob);
    expect(
      jsonDecode(await storage.readClaimBlob(network, _id, onLoad: (v) => v)),
      {'keys': 'original', 'expected_onchain_amount': 98000},
    );
  });

  test(
    'rescue restores a missing blob and the stored claim proceeds',
    () async {
      const network = LiquidNetwork.mainnet;
      final row = (_chain(status: 'claimable') as ChainSwapModel).copyWith(
        receiveAddress: 'bc1claim',
        claimFees: 500,
      );
      await rows.store(row);
      final before = await rawRows();
      stubRebuiltChainBlob(() async => '{"keys":"rebuilt"}');
      when(() => boltz.unsubscribeToSwaps(any())).thenAnswer((_) {});
      when(
        () => boltz.claimLbtcToBtcChainSwap(
          swapId: _id,
          claimBitcoinAddress: 'bc1claim',
          absoluteFees: 500,
          tryCooperate: true,
          counterpartyElectrum: any(named: 'counterpartyElectrum'),
          electrum: any(named: 'electrum'),
        ),
      ).thenAnswer((_) async {
        final blob = await storage.readClaimBlob(
          network,
          _id,
          onLoad: (v) => v,
        );
        expect(jsonDecode(blob), {
          'keys': 'rebuilt',
          'expected_onchain_amount': 98000,
        });
        return 'signed-claim';
      });
      when(
        () => boltz.broadcastChainSwapClaim(
          swapId: _id,
          signedTxHex: 'signed-claim',
          broadcastViaBoltz: false,
          electrum: any(named: 'electrum'),
        ),
      ).thenAnswer((_) async => 'claim-txid');

      final result = await repository.rescue(
        _restored(),
        walletId: 'open-btc',
        holds: _holdsAll,
        confirm: (ids) async {
          expect(ids, {'hidden-liquid', 'hidden-btc'});
          return const Ok(true);
        },
        confirmedLockupSat: 98000,
      );

      expect(result, isA<Ok<Swap?, SwapsFailure>>());
      expect(await rawRows(), before);
      expect(await storage.storedSwapBlob(network, _id), isNotNull);
      expect(
        await repository.claim(
          (result as Ok<Swap?, SwapsFailure>).value as ChainSwap,
        ),
        isA<Ok<String, SwapsFailure>>().having(
          (ok) => ok.value,
          'txid',
          'claim-txid',
        ),
      );
      expect(
        (await rows.fetch(network, _id) as ChainSwapModel).receiveTxid,
        'claim-txid',
      );
    },
  );

  test(
    'a stored blob repair rechecks both wallets after serialization',
    () async {
      const network = LiquidNetwork.mainnet;
      await rows.store(_chain(status: 'claimable'));
      final before = await rawRows();
      final views = FakeSwapsViewScope(
        wallets: {'open-btc', 'hidden-liquid', 'hidden-btc'},
      );
      stubRebuiltChainBlob(() async {
        views.wallets = {'open-btc', 'hidden-liquid'};
        return '{"keys":"rebuilt"}';
      });
      final watcher = _Watcher();

      final result = await RescueSwapUsecase(repository, watcher, views)
          .execute(
            restored: _restored(),
            selectedWalletId: 'open-btc',
            confirmedLockupSat: 98000,
          );

      expect((result as Err).failure, isA<SwapsAuthorizationFailure>());
      expect(await rawRows(), before);
      expect(await storage.storedSwapBlob(network, _id), isNull);
      expect(await rows.rescuedClaimAmount(network, _id), isNull);
      verifyZeroInteractions(watcher);
    },
  );

  test('a stored rescue keeps the published recovery blob', () async {
    const network = LiquidNetwork.mainnet;
    const blob = '{"keys":"published"}';
    await rows.store(_chain(status: 'claimable'));
    keychain.values['swap_$_id'] = blob;

    final result = await repository.rescue(
      _restored(),
      walletId: 'open-btc',
      holds: _holdsAll,
      confirm: _confirmAll,
    );

    expect(result, isA<Ok<Swap?, SwapsFailure>>());
    expect(keychain.values['swap_$_id'], blob);
    expect(await storage.storedSwapBlob(network, _id), isNull);
    expect(
      jsonDecode(await storage.readClaimBlob(network, _id, onLoad: (v) => v)),
      {'keys': 'published', 'expected_onchain_amount': 100000},
    );
  });

  test('a view switch during the last stored-claim wallet check cannot pin an amount', () async {
    const network = LiquidNetwork.mainnet;
    const blob = '{"keys":"original"}';
    await rows.store(_chain(status: 'claimable'));
    await storage.storeSwapBlob(network, _id, blob);
    final watcher = _Watcher();
    final views = _Views();
    final view = _View();
    var current = true;
    when(views.current).thenAnswer((_) async => Ok(view));
    when(() => view.id).thenReturn('original-view');
    when(() => view.isCurrent).thenAnswer((_) => current);
    when(() => view.holdsWallet(any())).thenAnswer((invocation) async {
      if (invocation.positionalArguments.single == 'hidden-btc') {
        current = false;
      }
      return const Ok(true);
    });

    final result = await RescueSwapUsecase(repository, watcher, views).execute(
      restored: _restored(),
      selectedWalletId: 'open-btc',
      confirmedLockupSat: 98000,
    );

    expect(result, isA<Err>());
    expect(
      await storage.readClaimBlob(network, _id, onLoad: (value) => value),
      blob,
    );
    verifyZeroInteractions(watcher);
  });

  test(
    'two concurrent rescues store one blob and one row, never merged',
    () async {
      final scans = Completer<void>();
      native.ChainSwap scanned(String blob) {
        final swap = _NativeChainSwap();
        when(() => swap.id).thenReturn(_id);
        when(() => swap.scriptAddress).thenReturn('lq1lockup');
        when(() => swap.outAmount).thenReturn(BigInt.from(100000));
        when(() => swap.refundIndex).thenReturn(BigInt.from(4));
        when(() => swap.direction)
            .thenReturn(native.ChainSwapDirection.lbtcToBtc);
        when(swap.toJson).thenAnswer((_) async => blob);
        return swap;
      }

      final blobs = [
        scanned('{"keys":"blob-a"}'),
        scanned('{"keys":"blob-b"}'),
      ];
      var scan = 0;
      when(() => boltz.getSwapMasterKey(environment: any(named: 'environment')))
          .thenAnswer(
            (_) async => const SwapMasterKeyModel(
              xprv: 'xprv',
              xpub: 'xpub',
              network: 'mainnet',
              mnemonic: 'ab cd',
              fingerprint: 'cafe0001',
            ),
          );
      when(
        () => boltz.restoreChainSwaps(
          swapMasterKey: any(named: 'swapMasterKey'),
          btcElectrumUrl: any(named: 'btcElectrumUrl'),
          lbtcElectrumUrl: any(named: 'lbtcElectrumUrl'),
        ),
      ).thenAnswer((_) async {
        final swap = blobs[scan++];
        await scans.future;
        return native.RestoredChainSwaps(swaps: [swap], skipped: const []);
      });
      when(() => boltz.chainSwapUserLockupTxid(any()))
          .thenAnswer((_) async => 'lockup');
      when(() => boltz.getSwapFees(any())).thenThrow(StateError('no fees'));

      Future<Swap?> rescue(String receive) => repository.rescueSwap(
        restored: _restored(),
        sendWalletId: 'open-liquid',
        receiveWalletId: receive,
        confirmedLockupSat: 98000,
        btcElectrumUrl: 'ssl://btc',
        lbtcElectrumUrl: 'ssl://lbtc',
      );

      final both = Future.wait([rescue('btc-a'), rescue('btc-b')]);
      scans.complete();
      await both;

      final row = await rows.fetch(LiquidNetwork.mainnet, _id);
      final blob = keychain.values.entries
          .where((entry) => entry.key.contains(_id))
          .single
          .value;
      final winner = (row as ChainSwapModel).receiveWalletId;
      final data = jsonDecode(blob) as Map<String, dynamic>;
      expect(data['keys'], winner == 'btc-a' ? 'blob-a' : 'blob-b');
      expect(data['expected_onchain_amount'], 98000);
      expect(row.expectedOnchainAmount, 98000);
    },
  );

  test(
    'rescue leaves a falsely completed swap untouched; the watcher reopens it',
    () async {
      // Completed without a claim txid while the scan still finds the funds.
      await rows.store(_chain(status: 'completed'));
      await storage.storeSwapBlob(LiquidNetwork.mainnet, _id, '{}');
      final before = await rawRows();

      final result = await repository.rescue(
        _restored(),
        walletId: 'open-btc',
        holds: _holdsAll,
        confirm: _confirmAll,
      );

      final swap = (result as Ok<Swap?, SwapsFailure>).value;
      expect(swap?.status, SwapStatus.completed);
      expect(await rawRows(), before);
      expect(walletReads, 0);
      verifyNever(() => boltz.reconcileSwaps(any()));

      // The watcher's own reopen logic changes the status, wallets kept.
      final watcher = SwapWatcher(
        store: SwapStoreImpl(storage: storage, environment: NetworkEnv.mainnet),
        resolvers: {SwapProvider.boltz: repository},
      );
      if (swap == null) fail('the stored swap is returned');
      await watcher.reevaluate(swap);
      watcher.suspend();

      final stored = (await rows.fetch(LiquidNetwork.mainnet, _id))?.toEntity();
      expect(stored?.status, SwapStatus.claimable);
      expect(stored?.walletIds, {'hidden-liquid', 'hidden-btc'});
    },
  );

  test('a proven settlement is left as it is', () async {
    final settled = _chain(status: 'completed', receiveTxid: 'claim');
    await rows.store(settled);

    final result = await repository.rescue(
      _restored(),
      walletId: 'open-btc',
      holds: _holdsAll,
      confirm: _confirmAll,
    );

    expect(
      (result as Ok<Swap?, SwapsFailure>).value?.status,
      SwapStatus.completed,
    );
    expect(
      (await rows.fetch(LiquidNetwork.mainnet, _id))?.toJson(),
      settled.toJson(),
    );
    verifyNever(() => boltz.reconcileSwaps(any()));
  });

  group('two swaps sharing an id on both chains', () {
    native.ChainSwap scanned(String blob) {
      final swap = _NativeChainSwap();
      when(() => swap.id).thenReturn(_id);
      when(() => swap.scriptAddress).thenReturn('bc1lockup');
      when(() => swap.outAmount).thenReturn(BigInt.from(100000));
      when(() => swap.refundIndex).thenReturn(BigInt.from(7));
      when(() => swap.direction)
          .thenReturn(native.ChainSwapDirection.btcToLbtc);
      when(swap.toJson).thenAnswer((_) async => blob);
      return swap;
    }

    // The Bitcoin-side swap: it locks BTC, and refunds there.
    final bitcoinSide = RestoredSwap(
      environment: NetworkEnv.mainnet,
      id: _id,
      kind: RestoredSwapKind.crossChain,
      status: SwapStatus.failed,
      recoverable: true,
      amountSat: 100000,
      createdAt: DateTime(2026, 12),
      fromAsset: 'BTC',
      toAsset: 'L-BTC',
    );

    test(
      'the list offers it and the rescue stores it on its own chain',
      () async {
        final liquidRow = _chain();
        await rows.store(liquidRow);
        final store = SwapStoreImpl(
          storage: storage,
          environment: NetworkEnv.mainnet,
        );
        final resolver = _Resolver();
        when(() => resolver.restore(view: null))
            .thenAnswer((_) async => Ok([_restored(), bitcoinSide]));

        final listed =
            (await RestoreSwapsUsecase(
                      resolver,
                      ViewScopedSwapStore(store, store, FakeSwapsViewScope()),
                      store,
                    ).execute()
                    as Ok<List<RestorableSwap>, SwapsFailure>)
                .value;
        expect(
          [for (final r in listed) (r.swap.fromAsset, r.existsLocally)],
          [('L-BTC', true), ('BTC', false)],
        );

        when(
          () => boltz.restoreChainSwaps(
            swapMasterKey: any(named: 'swapMasterKey'),
            btcElectrumUrl: any(named: 'btcElectrumUrl'),
            lbtcElectrumUrl: any(named: 'lbtcElectrumUrl'),
          ),
        ).thenAnswer(
          (_) async => native.RestoredChainSwaps(
            swaps: [scanned('bitcoin-blob')],
            skipped: const [],
          ),
        );
        final watcher = _Watcher();
        when(() => watcher.reevaluate(any(), funds: any(named: 'funds')))
            .thenAnswer((_) async => const Ok(null));

        final rescued = await RescueSwapUsecase(
          repository,
          watcher,
          FakeSwapsViewScope(),
        ).execute(restored: bitcoinSide, selectedWalletId: 'open-btc');

        expect(rescued, isA<Ok<void, SwapsFailure>>());
        final driven =
            verify(() => watcher.reevaluate(captureAny(), funds: bitcoinSide))
                    .captured
                    .single
                as Swap;
        expect(driven.network, BitcoinNetwork.mainnet);
        expect(
          (await rows.fetch(BitcoinNetwork.mainnet, _id))?.toEntity().walletId,
          'open-btc',
        );
        expect(
          (await rows.fetch(LiquidNetwork.mainnet, _id))?.toJson(),
          liquidRow.toJson(),
        );
        expect(
          keychain.values.entries
              .where(
                (e) => e.key.contains(BitcoinNetwork.mainnet.persistenceCode),
              )
              .single
              .value,
          'bitcoin-blob',
        );
      },
    );
  });

  test(
    'a lockup never recorded is refunded from the restore evidence',
    () async {
      // The app died after broadcasting the lockup, before recording it: the
      // row says failed with no lockup, the provider still finds the funds.
      await rows.store(_chain(status: 'failed', sendTxid: null));
      await storage.storeSwapBlob(LiquidNetwork.mainnet, _id, '{}');
      final failed = RestoredSwap(
        environment: NetworkEnv.mainnet,
        id: _id,
        kind: RestoredSwapKind.crossChain,
        status: SwapStatus.failed,
        recoverable: true,
        amountSat: 100000,
        createdAt: DateTime(2026, 12),
        fromAsset: 'L-BTC',
        toAsset: 'BTC',
      );
      final before = await rawRows();

      final swap = (await repository.rescue(
        failed,
        walletId: 'open-liquid',
        holds: _holdsAll,
        confirm: _confirmAll,
      ) as Ok<Swap?, SwapsFailure>).value;
      expect(await rawRows(), before);
      expect(swap?.nextAction, SwapAction.none);

      final watcher = SwapWatcher(
        store: SwapStoreImpl(storage: storage, environment: NetworkEnv.mainnet),
        resolvers: {SwapProvider.boltz: repository},
      );
      if (swap == null) fail('the stored swap is returned');
      await watcher.reevaluate(swap, funds: failed);
      watcher.suspend();

      final stored = (await rows.fetch(LiquidNetwork.mainnet, _id))?.toEntity();
      expect(stored?.status, SwapStatus.refundable);
      expect(stored?.nextAction, SwapAction.refund);
      expect(stored?.walletIds, {'hidden-liquid', 'hidden-btc'});
    },
  );

  group('a claim picks its refund side only among held wallets', () {
    setUp(() {
      wallets = const [
        SwapWalletInfo(
          id: 'open-btc',
          isLiquid: false,
          isDefault: true,
          fingerprint: 'f00dbabe',
        ),
        SwapWalletInfo(id: 'hidden-liquid', isLiquid: true, isDefault: true),
        SwapWalletInfo(id: 'open-liquid', isLiquid: true, isDefault: false),
      ];
      final scanned = _NativeChainSwap();
      when(() => scanned.id).thenReturn(_id);
      when(() => scanned.scriptAddress).thenReturn('lq1lockup');
      when(() => scanned.outAmount).thenReturn(BigInt.from(100000));
      when(() => scanned.refundIndex).thenReturn(BigInt.from(4));
      when(() => scanned.direction)
          .thenReturn(native.ChainSwapDirection.lbtcToBtc);
      when(scanned.toJson).thenAnswer((_) async => '{"keys":"claim-blob"}');
      when(
        () => boltz.restoreChainSwaps(
          swapMasterKey: any(named: 'swapMasterKey'),
          btcElectrumUrl: any(named: 'btcElectrumUrl'),
          lbtcElectrumUrl: any(named: 'lbtcElectrumUrl'),
        ),
      ).thenAnswer(
        (_) async =>
            native.RestoredChainSwaps(swaps: [scanned], skipped: const []),
      );
    });

    Future<Result<bool, SwapsFailure>> view(String id) async =>
        Ok(id.startsWith('open-'));

    test('a hidden default wallet is never the refund side', () async {
      final result = await repository.rescue(
        _restored(),
        walletId: 'open-btc',
        holds: view,
        confirm: _confirmAll,
      );

      expect(result, isA<Ok<Swap?, SwapsFailure>>());
      final row = (await rows.fetch(LiquidNetwork.mainnet, _id))?.toEntity();
      expect(row?.walletIds, {'open-liquid', 'open-btc'});
    });

    test('no held wallet on the refund side refuses the rescue', () async {
      final result = await repository.rescue(
        _restored(),
        walletId: 'open-btc',
        holds: (id) async => Ok(id == 'open-btc'),
        confirm: _confirmAll,
      );

      expect(result, isA<Err<Swap?, SwapsFailure>>());
      expect(await rows.fetch(LiquidNetwork.mainnet, _id), isNull);
      expect(keychain.values.keys.where((key) => key.contains(_id)), isEmpty);
    });

    test('a selected wallet the view does not hold is refused', () async {
      final result = await repository.rescue(
        _restored(),
        walletId: 'open-btc',
        holds: (id) async => Ok(id != 'open-btc'),
        confirm: _confirmAll,
      );

      expect(result, isA<Err<Swap?, SwapsFailure>>());
      expect(await rows.fetch(LiquidNetwork.mainnet, _id), isNull);
    });
  });

  test('a rescue keeps the recovery keys of its own chain direction', () async {
    native.ChainSwap scanned(native.ChainSwapDirection direction, String blob) {
      final swap = _NativeChainSwap();
      when(() => swap.id).thenReturn(_id);
      when(() => swap.direction).thenReturn(direction);
      when(() => swap.scriptAddress).thenReturn('lockup-$blob');
      when(() => swap.outAmount).thenReturn(BigInt.from(100000));
      when(() => swap.refundIndex).thenReturn(BigInt.from(9));
      when(swap.toJson).thenAnswer((_) async => blob);
      return swap;
    }

    // Unfavourable order: the other direction's object comes first.
    when(
      () => boltz.restoreChainSwaps(
        swapMasterKey: any(named: 'swapMasterKey'),
        btcElectrumUrl: any(named: 'btcElectrumUrl'),
        lbtcElectrumUrl: any(named: 'lbtcElectrumUrl'),
      ),
    ).thenAnswer(
      (_) async => native.RestoredChainSwaps(
        swaps: [
          scanned(native.ChainSwapDirection.lbtcToBtc, 'liquid-keys'),
          scanned(native.ChainSwapDirection.btcToLbtc, 'bitcoin-keys'),
        ],
        skipped: const [],
      ),
    );
    final bitcoinSide = RestoredSwap(
      environment: NetworkEnv.mainnet,
      id: _id,
      kind: RestoredSwapKind.crossChain,
      status: SwapStatus.failed,
      recoverable: true,
      amountSat: 100000,
      createdAt: DateTime(2026, 12),
      fromAsset: 'BTC',
      toAsset: 'L-BTC',
    );

    final result = await repository.rescue(
      bitcoinSide,
      walletId: 'open-btc',
      holds: _holdsAll,
      confirm: _confirmAll,
    );

    expect(result, isA<Ok<Swap?, SwapsFailure>>());
    final row =
        (await rows.fetch(BitcoinNetwork.mainnet, _id)) as ChainSwapModel?;
    expect(row?.paymentAddress, 'lockup-bitcoin-keys');
    expect(
      keychain.values.entries.where((e) => e.key.contains(_id)).single.value,
      'bitcoin-keys',
    );
  });

  group('a session change during the scan writes nothing', () {
    late FakeSwapsViewScope views;
    late void Function() change;
    late _Watcher watcher;
    late _NativeChainSwap scanned;

    setUp(() {
      views = FakeSwapsViewScope(id: 'a');
      watcher = _Watcher();
      scanned = _NativeChainSwap();
      when(() => scanned.id).thenReturn(_id);
      when(() => scanned.direction)
          .thenReturn(native.ChainSwapDirection.lbtcToBtc);
      when(() => scanned.scriptAddress).thenReturn('lq1lockup');
      when(() => scanned.outAmount).thenReturn(BigInt.from(100000));
      when(() => scanned.refundIndex).thenReturn(BigInt.from(4));
      when(scanned.toJson).thenAnswer((_) async => '{"keys":"claim-blob"}');
      when(
        () => boltz.restoreChainSwaps(
          swapMasterKey: any(named: 'swapMasterKey'),
          btcElectrumUrl: any(named: 'btcElectrumUrl'),
          lbtcElectrumUrl: any(named: 'lbtcElectrumUrl'),
        ),
      ).thenAnswer((_) async {
        change();
        return native.RestoredChainSwaps(swaps: [scanned], skipped: const []);
      });
    });

    Future<void> expectNothingWritten() async {
      final result = await RescueSwapUsecase(
        repository,
        watcher,
        views,
      ).execute(restored: _restored(), selectedWalletId: 'open-btc');

      expect(result, isA<Err<void, SwapsFailure>>());
      expect(await rows.fetch(LiquidNetwork.mainnet, _id), isNull);
      expect(keychain.values.keys.where((key) => key.contains(_id)), isEmpty);
      verifyNever(() => watcher.reevaluate(any(), funds: any(named: 'funds')));
    }

    test('a view switch', () async {
      change = () => views.id = 'b';
      await expectNothingWritten();
    });

    test('a wallet the rescue names leaving the view', () async {
      change = () => views.wallets = {'open-btc'};
      await expectNothingWritten();
    });

    test('a view switch while the recovery blob is serialized', () async {
      change = () {};
      when(scanned.toJson).thenAnswer((_) async {
        await pumpEventQueue();
        views.id = 'b';
        return '{"keys":"claim-blob"}';
      });
      await expectNothingWritten();
    });
  });

  group('a failed reopen from the restore evidence', () {
    final failed = RestoredSwap(
      environment: NetworkEnv.mainnet,
      id: _id,
      kind: RestoredSwapKind.crossChain,
      status: SwapStatus.failed,
      recoverable: true,
      amountSat: 100000,
      createdAt: DateTime(2026, 12),
      fromAsset: 'L-BTC',
      toAsset: 'BTC',
    );

    test('is returned by the watcher and leaves the row as it was', () async {
      await rows.store(_chain(status: 'failed', sendTxid: null));
      await database.customStatement(
        'CREATE TRIGGER refuse_update BEFORE UPDATE ON swaps '
        "BEGIN SELECT RAISE(FAIL, 'disk full'); END",
      );
      final model = await rows.fetch(LiquidNetwork.mainnet, _id);
      if (model == null) fail('the failed row is stored');
      final swap = model.toEntity();
      final watcher = SwapWatcher(
        store: SwapStoreImpl(storage: storage, environment: NetworkEnv.mainnet),
        resolvers: {SwapProvider.boltz: repository},
      );

      final result = await watcher.reevaluate(swap, funds: failed);
      watcher.suspend();

      expect((result as Err).failure, isA<SwapsStorageFailure>());
      expect((await rows.fetch(LiquidNetwork.mainnet, _id))?.status, 'failed');
    });

    test('fails the rescue so it can be retried', () async {
      await rows.store(_chain(status: 'failed', sendTxid: null));
      await storage.storeSwapBlob(LiquidNetwork.mainnet, _id, '{}');
      final watcher = _Watcher();
      when(() => watcher.reevaluate(any(), funds: any(named: 'funds')))
          .thenAnswer((_) async => const Err(SwapsStorageFailure('disk full')));

      final result = await RescueSwapUsecase(
        repository,
        watcher,
        FakeSwapsViewScope(),
      ).execute(restored: failed, selectedWalletId: 'open-liquid');

      expect((result as Err).failure, isA<SwapsStorageFailure>());
    });
  });

  test(
    're-evaluation drives only the row of the swap\'s own network',
    () async {
      final liquid = _chain();
      final bitcoin = SwapModel.chain(
        id: _id,
        type: SwapType.bitcoinToLiquid.name,
        status: 'pending',
        network: BitcoinNetwork.mainnet.persistenceCode,
        keyIndex: 5,
        creationTime: DateTime(2026, 11).millisecondsSinceEpoch,
        sendWalletId: 'open-btc',
        receiveWalletId: 'open-liquid',
        paymentAddress: 'bc1lockup',
        paymentAmount: 100000,
        sendTxid: 'btc-lockup',
      );
      await rows.store(liquid);
      await rows.store(bitcoin);
      final resolver = _Resolver();
      when(
        () => resolver.verifyCompletions(
          swapId: any(named: 'swapId'),
          network: any(named: 'network'),
          funds: any(named: 'funds'),
        ),
      ).thenAnswer((_) async => const Ok(null));
      final driven = <Swap>[];
      when(() => resolver.resolve(any())).thenAnswer((invocation) async {
        final swap = invocation.positionalArguments.single as Swap;
        driven.add(swap);
        return Ok(swap);
      });
      final watcher = SwapWatcher(
        store: SwapStoreImpl(storage: storage, environment: NetworkEnv.mainnet),
        resolvers: {SwapProvider.boltz: resolver},
      );

      final result = await watcher.reevaluate(bitcoin.toEntity());
      watcher.suspend();

      expect(result, isA<Ok<void, SwapsFailure>>());
      expect(
        [for (final swap in driven) swap.network],
        [BitcoinNetwork.mainnet],
      );
    },
  );

  test('evidence of funds never reopens a proven settlement', () async {
    await rows.store(_chain(status: 'completed', receiveTxid: 'claim'));
    final before = await rawRows();
    final watcher = SwapWatcher(
      store: SwapStoreImpl(storage: storage, environment: NetworkEnv.mainnet),
      resolvers: {SwapProvider.boltz: repository},
    );
    final settled = (await rows.fetch(LiquidNetwork.mainnet, _id))?.toEntity();
    if (settled == null) fail('the settled row is stored');

    final result = await watcher.reevaluate(settled, funds: _restored());
    watcher.suspend();

    expect(result, isA<Ok<void, SwapsFailure>>());
    expect(await rawRows(), before);
    expect(settled.nextAction, SwapAction.none);
    expect(addressRequests, 0, reason: 'no claim or refund started');
  });

  test('a failed re-read fails the re-evaluation', () async {
    final store = _Store();
    when(store.all)
        .thenAnswer((_) async => const Err(SwapsStorageFailure('disk')));
    final resolver = _Resolver();
    when(
      () => resolver.verifyCompletions(
        swapId: any(named: 'swapId'),
        network: any(named: 'network'),
        funds: any(named: 'funds'),
      ),
    ).thenAnswer((_) async => const Ok(null));
    final watcher = SwapWatcher(
      store: store,
      resolvers: {SwapProvider.boltz: resolver},
    );

    final result = await watcher.reevaluate(_chain().toEntity());
    watcher.suspend();

    expect((result as Err).failure, isA<SwapsStorageFailure>());
    verifyNever(() => resolver.resolve(any()));
  });

  test('a hidden same-id row never changes what the view watches', () async {
    final visible = _chain(receiveWalletId: 'open-btc');
    final hidden = SwapModel.chain(
      id: _id,
      type: SwapType.bitcoinToLiquid.name,
      status: 'pending',
      network: BitcoinNetwork.mainnet.persistenceCode,
      keyIndex: 5,
      creationTime: DateTime(2026, 11).millisecondsSinceEpoch,
      sendWalletId: 'hidden-btc',
      receiveWalletId: 'hidden-liquid',
      paymentAddress: 'bc1lockup',
      paymentAmount: 100000,
      sendTxid: 'btc-lockup',
    );
    // The view holds both wallets of the Liquid row, not the Bitcoin row's.
    final views = FakeSwapsViewScope(wallets: {'hidden-liquid', 'open-btc'});

    Future<List<String>> watched({required bool withHidden}) async {
      final database = BoltzSwapsDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final rows = DriftSwapRowStore(database);
      final storage = SwapStorage(
        rows: rows,
        secrets: ReproKeychainBackend().capability,
      );
      final store = SwapStoreImpl(
        storage: storage,
        environment: NetworkEnv.mainnet,
      );
      await rows.store(visible);
      if (withHidden) await rows.store(hidden);
      final seen = <String>[];
      final subscription = ViewScopedSwapStore(store, store, views)
          .watch(_id)
          .listen(
            (read) => seen.add(switch (read) {
              Ok(:final value) => value.status.name,
              Err(:final failure) => 'failed: $failure',
            }),
          );
      await pumpEventQueue();
      if (withHidden) {
        await rows.store(hidden.copyWith(status: 'paid'));
        await pumpEventQueue();
      }
      await rows.store(visible.copyWith(status: 'paid'));
      await pumpEventQueue();
      await subscription.cancel();
      return seen;
    }

    final alone = await watched(withHidden: false);
    final beside = await watched(withHidden: true);

    expect(alone, ['pending', 'paid']);
    expect(beside, alone);
  });
}
