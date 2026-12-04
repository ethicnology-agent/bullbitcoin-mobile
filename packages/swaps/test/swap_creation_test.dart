import 'package:swaps/src/domain/usecases/retry_swap_usecase.dart';
import 'package:swaps/src/domain/swap_resolver.dart' show SwapResolver;
import 'package:swaps/src/domain/swap_watcher.dart' show SwapWatcher;
import 'package:swaps/src/domain/usecases/rescue_swap_usecase.dart';
import 'package:swaps/src/domain/usecases/restore_swaps_usecase.dart';
import 'package:swaps/swaps.dart';
import 'package:swaps/src/domain/swap_candidates.dart';
import 'package:swaps/src/domain/swap_rescuer.dart';
import 'package:swaps/src/util.dart';
import 'package:swaps/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:primitives/primitives.dart';
import 'package:test/test.dart';

class _MockBoltzSwaps extends Mock implements BoltzSwaps {}

class _MockSwapResolver extends Mock implements SwapResolver, SwapRescuer {}

class _MockSwapStore extends Mock implements SwapStore {}

class _MockChainSwap extends Mock implements ChainSwap {}

class _MockLnSendSwap extends Mock implements LnSendSwap {}

class _MockLnReceiveSwap extends Mock implements LnReceiveSwap {}

class _MockSwapWatcher extends Mock implements SwapWatcher {}

class _MockSwapCandidates extends Mock implements SwapCandidates {}

BoltzApiException _status(String status) => BoltzApiException(
  kind: 'HTTPStatusNotSuccess',
  message: 'HTTP Status Not Success: $status, {"error":"x"}',
);

RestoredSwap _restored(String id, {bool recoverable = true}) => RestoredSwap(
  id: id,
  kind: RestoredSwapKind.crossChain,
  status: SwapStatus.refundable,
  recoverable: recoverable,
  amountSat: 100000,
  createdAt: DateTime(2026, 7),
  fromAsset: 'L-BTC',
  toAsset: 'BTC',
);

void main() {
  group('BoltzApiException', () {
    test('reads the status code Boltz answered with', () {
      expect(_status("418 I'm a teapot").statusCode, 418);
      expect(_status('503 Service Unavailable').statusCode, 503);
    });

    test('treats no answer, server errors and 418 as unreachable', () {
      expect(
        BoltzApiException(
          kind: 'HTTP',
          message: 'error sending request',
        ).isUnreachable,
        isTrue,
      );
      expect(_status('502 Bad Gateway').isUnreachable, isTrue);
      expect(_status("418 I'm a teapot").isUnreachable, isTrue);
      expect(_status('400 Bad Request').isUnreachable, isFalse);
      expect(
        BoltzApiException(kind: 'Generic', message: 'x').isUnreachable,
        isFalse,
      );
    });

    test('classifies into the creation failures', () {
      expect(
        classifySwapCreationFailure(_status("418 I'm a teapot")),
        isA<SwapsNetworkFailure>(),
      );
      expect(
        classifySwapCreationFailure(_status('400 Bad Request')),
        isA<SwapsBoltzRejectedFailure>(),
      );
      expect(
        classifySwapCreationFailure(
          SwapsException('no default bitcoin wallet seed'),
        ),
        isA<SwapsMasterKeyUnavailableFailure>(),
      );
      expect(
        classifySwapCreationFailure(
          const SwapsAmountOutOfLimitsException(minSat: 25000, maxSat: 1000000),
        ),
        isA<SwapsAmountOutOfLimitsFailure>(),
      );
    });
  });

  late _MockBoltzSwaps boltz;
  late _MockSwapResolver resolver;
  late _MockSwapStore store;
  late _MockSwapWatcher watcher;

  setUpAll(() {
    registerFallbackValue(_MockChainSwap() as Swap);
    registerFallbackValue(_restored('fallback'));
    registerFallbackValue(
      (String _) async => const Ok<bool, SwapsFailure>(true),
    );
    registerFallbackValue(
      (Set<String> _) async => const Ok<bool, SwapsFailure>(true),
    );
  });

  setUp(() {
    boltz = _MockBoltzSwaps();
    resolver = _MockSwapResolver();
    store = _MockSwapStore();
    watcher = _MockSwapWatcher();
    when(() => watcher.processSwap(any())).thenAnswer((_) async {});
    when(() => watcher.reevaluate(any(), funds: any(named: 'funds')))
        .thenAnswer((_) async => const Ok(null));
  });

  group('chain swap creation', () {
    test('creates Liquid to Bitcoin into a wallet', () async {
      final swap = _MockChainSwap();
      when(
        () => boltz.createLiquidToBitcoinSwap(
          sendWalletId: 'w-liquid',
          amountSat: 50000,
          destination: const ToWallet('w-btc'),
        ),
      ).thenAnswer((_) async => Ok(swap));

      final result = await CreateLiquidToBitcoinSwapUsecase(boltz).execute(
        sendWalletId: 'w-liquid',
        amountSat: 50000,
        destination: const ToWallet('w-btc'),
      );

      expect((result as Ok).value, same(swap));
    });

    test('creates Bitcoin to Liquid to an address', () async {
      final swap = _MockChainSwap();
      when(
        () => boltz.createBitcoinToLiquidSwap(
          sendWalletId: 'w-btc',
          amountSat: 50000,
          destination: const ToAddress('lq1external'),
        ),
      ).thenAnswer((_) async => Ok(swap));

      final result = await CreateBitcoinToLiquidSwapUsecase(boltz).execute(
        sendWalletId: 'w-btc',
        amountSat: 50000,
        destination: const ToAddress('lq1external'),
      );

      expect((result as Ok).value, same(swap));
    });

    test('a refused creation is returned', () async {
      when(
        () => boltz.createBitcoinToLiquidSwap(
          sendWalletId: 'w-btc',
          amountSat: 1000,
          destination: const ToWallet('w-liquid'),
        ),
      ).thenAnswer(
        (_) async => const Err(
          SwapsAmountOutOfLimitsFailure(minSat: 25000, maxSat: 1000000),
        ),
      );

      final result = await CreateBitcoinToLiquidSwapUsecase(boltz).execute(
        sendWalletId: 'w-btc',
        amountSat: 1000,
        destination: const ToWallet('w-liquid'),
      );

      expect((result as Err).failure, isA<SwapsAmountOutOfLimitsFailure>());
    });
  });

  group('lightning swap creation', () {
    test('pays an invoice from Liquid through the Liquid pair', () async {
      final swap = _MockLnSendSwap();
      when(
        () => boltz.createLiquidToLightningSwap(
          walletId: 'w-liquid',
          invoice: 'lnbc1',
        ),
      ).thenAnswer((_) async => Ok(swap));

      final result = await CreateLiquidToLightningSwapUsecase(boltz)
          .execute(walletId: 'w-liquid', invoice: 'lnbc1');

      expect((result as Ok).value, same(swap));
    });

    test('a Boltz refusal is returned as rejected', () async {
      when(
        () => boltz.createBitcoinToLightningSwap(
          walletId: 'w-btc',
          invoice: 'lnbc1',
        ),
      ).thenAnswer((_) async => const Err(SwapsBoltzRejectedFailure()));

      final result = await CreateBitcoinToLightningSwapUsecase(boltz)
          .execute(walletId: 'w-btc', invoice: 'lnbc1');

      expect((result as Err).failure, isA<SwapsBoltzRejectedFailure>());
    });

    test('receives into Liquid through the Liquid reverse pair', () async {
      final swap = _MockLnReceiveSwap();
      when(
        () => boltz.createLightningToLiquidSwap(
          walletId: 'w-liquid',
          amountSat: 50000,
          description: 'coffee',
        ),
      ).thenAnswer((_) async => Ok(swap));

      final result = await CreateLightningToLiquidSwapUsecase(
        boltz,
      ).execute(walletId: 'w-liquid', amountSat: 50000, description: 'coffee');

      expect((result as Ok).value, same(swap));
    });

    test('receives into Bitcoin through the Bitcoin reverse pair', () async {
      when(
        () => boltz.createLightningToBitcoinSwap(
          walletId: 'w-btc',
          amountSat: 50000,
        ),
      ).thenAnswer((_) async => const Err(SwapsBoltzUnavailableFailure()));

      final result = await CreateLightningToBitcoinSwapUsecase(boltz)
          .execute(walletId: 'w-btc', amountSat: 50000);

      expect((result as Err).failure, isA<SwapsBoltzUnavailableFailure>());
    });
  });

  group('GetSwapLimitsAndFeesUsecase', () {
    test('returns the provider\'s answer', () async {
      when(() => boltz.limitsAndFees(SwapType.bitcoinToLiquid))
          .thenAnswer((_) async => const Err(SwapsBoltzUnavailableFailure()));

      final result = await GetSwapLimitsAndFeesUsecase(boltz)
          .execute(SwapType.bitcoinToLiquid);

      expect((result as Err).failure, isA<SwapsBoltzUnavailableFailure>());
    });
  });

  group('RecordSwapLockupUsecase', () {
    test('records the lockup', () async {
      final swap = _MockChainSwap();
      when(
        () =>
            resolver.recordLockup(swapId: 's1', txid: 'tx', lockupFeeSat: 300),
      ).thenAnswer((_) async => Ok(swap));

      final result = await RecordSwapLockupUsecase(resolver)
          .execute(swapId: 's1', txid: 'tx', lockupFeeSat: 300);

      expect((result as Ok).value, same(swap));
    });

    test('reports a failure when the lockup cannot be recorded', () async {
      when(() => resolver.recordLockup(swapId: 's1', txid: 'tx'))
          .thenAnswer((_) async => const Err(SwapsUnexpectedFailure('locked')));

      final result = await RecordSwapLockupUsecase(resolver)
          .execute(swapId: 's1', txid: 'tx');

      expect(result, isA<Err>());
    });
  });

  group('RestoreSwapsUsecase', () {
    test('offers what is missing here or stored but unresolved', () async {
      final stuck = Swap.chain(
        id: 'stuck',
        keyIndex: 0,
        type: SwapType.liquidToBitcoin,
        status: SwapStatus.completed,
        network: LiquidNetwork.mainnet,
        creationTime: DateTime(2026, 7),
        sendWalletId: 'w-liquid',
        paymentAddress: 'lq1lockup',
        paymentAmount: 100000,
        sendTxid: 'lockup-txid',
      );
      when(
        () => resolver.restore(view: null),
      ).thenAnswer((_) async => Ok([_restored('missing'), _restored('stuck')]));
      when(() => store.all()).thenAnswer((_) async => Ok([stuck]));
      final stored = _MockSwapCandidates();
      when(stored.storedIdentities).thenAnswer(
        (_) async => Ok({(LiquidNetwork.mainnet.persistenceCode, 'stuck')}),
      );

      final result = await RestoreSwapsUsecase(
        resolver,
        store,
        stored,
      ).execute();

      final restorable =
          (result as Ok<List<RestorableSwap>, SwapsFailure>).value;
      expect(restorable.map((r) => r.swap.id), ['missing', 'stuck']);
      expect(restorable.map((r) => r.existsLocally), [false, true]);
      expect(restorable.every((r) => r.isRescuable), isTrue);
    });

    test('a provider failure is returned', () async {
      when(() => resolver.restore(view: null))
          .thenAnswer((_) async => const Err(SwapsBoltzUnavailableFailure()));

      final result = await RestoreSwapsUsecase(
        resolver,
        store,
        _MockSwapCandidates(),
      ).execute();

      expect((result as Err).failure, isA<SwapsBoltzUnavailableFailure>());
      verifyNever(() => store.all());
    });
  });

  group('RescueSwapUsecase', () {
    test('drives the rescued swap and reports success', () async {
      final rescued = _MockChainSwap();
      when(() => rescued.id).thenReturn('r1');
      when(() => rescued.walletIds).thenReturn({'w-liquid', 'w-btc'});
      final restored = _restored('r1');
      when(
        () => resolver.rescue(
          restored,
          walletId: 'w-liquid',
          holds: any(named: 'holds'),
          confirm: any(named: 'confirm'),
        ),
      ).thenAnswer((_) async => Ok(rescued));

      final result = await RescueSwapUsecase(
        resolver,
        watcher,
        FakeSwapsViewScope(wallets: {'w-liquid', 'w-btc'}),
      ).execute(restored: restored, selectedWalletId: 'w-liquid');

      expect(result, isA<Ok<void, SwapsFailure>>());
      verify(() => watcher.ensureRunning()).called(1);
      verify(() => watcher.reevaluate(rescued, funds: restored)).called(1);
      verifyNever(() => store.get(any()));
    });

    test('the amount seen on chain reaches the resolver', () async {
      final rescued = _MockChainSwap();
      when(() => rescued.id).thenReturn('r1');
      when(() => rescued.walletIds).thenReturn({'w-liquid'});
      final restored = _restored('r1');
      when(
        () => resolver.rescue(
          restored,
          walletId: 'w-liquid',
          confirmedLockupSat: 123,
          holds: any(named: 'holds'),
          confirm: any(named: 'confirm'),
        ),
      ).thenAnswer((_) async => Ok(rescued));

      await RescueSwapUsecase(
        resolver,
        watcher,
        FakeSwapsViewScope(wallets: {'w-liquid'}),
      ).execute(
        restored: restored,
        selectedWalletId: 'w-liquid',
        confirmedLockupSat: 123,
      );

      verify(
        () => resolver.rescue(
          restored,
          walletId: 'w-liquid',
          confirmedLockupSat: 123,
          holds: any(named: 'holds'),
          confirm: any(named: 'confirm'),
        ),
      ).called(1);
    });

    test('a refused rescue drives nothing', () async {
      final restored = _restored('r1');
      when(
        () => resolver.rescue(
          restored,
          walletId: 'w-btc',
          holds: any(named: 'holds'),
          confirm: any(named: 'confirm'),
        ),
      ).thenAnswer((_) async => const Err(SwapsUnexpectedFailure('side')));

      final result = await RescueSwapUsecase(
        resolver,
        watcher,
        FakeSwapsViewScope(),
      ).execute(restored: restored, selectedWalletId: 'w-btc');

      expect(result, isA<Err>());
      verifyNever(() => watcher.reevaluate(any(), funds: any(named: 'funds')));
    });

    test('never pays into a wallet the open view does not hold', () async {
      final restored = _restored('r1');

      final result = await RescueSwapUsecase(
        resolver,
        watcher,
        FakeSwapsViewScope(wallets: {'w-btc'}),
      ).execute(restored: restored, selectedWalletId: 'w-liquid');

      expect(result, isA<Err>());
      verifyNever(
        () => resolver.rescue(
          any(),
          walletId: any(named: 'walletId'),
          holds: any(named: 'holds'),
          confirm: any(named: 'confirm'),
        ),
      );
      verifyNever(() => watcher.reevaluate(any(), funds: any(named: 'funds')));
    });

    test('an unreadable view refuses the rescue', () async {
      final result = await RescueSwapUsecase(
        resolver,
        watcher,
        FakeSwapsViewScope(failure: const SwapsStorageFailure()),
      ).execute(restored: _restored('r1'), selectedWalletId: 'w-liquid');

      expect((result as Err).failure, isA<SwapsStorageFailure>());
      verifyNever(
        () => resolver.rescue(
          any(),
          walletId: any(named: 'walletId'),
          holds: any(named: 'holds'),
          confirm: any(named: 'confirm'),
        ),
      );
    });
  });

  group('RetrySwapUsecase', () {
    Swap chain({required Network network, required String send}) => Swap.chain(
      id: 'shared000001',
      keyIndex: 0,
      type: network is LiquidNetwork
          ? SwapType.liquidToBitcoin
          : SwapType.bitcoinToLiquid,
      status: SwapStatus.refundable,
      network: network,
      creationTime: DateTime(2026, 12),
      sendWalletId: send,
      paymentAddress: 'lockup',
      paymentAmount: 100000,
      sendTxid: 'lockup-txid',
    );

    test('retries the swap the view-scoped read authorizes', () async {
      final visible = chain(network: LiquidNetwork.mainnet, send: 'liquid');
      final stale = visible.copyWith(status: SwapStatus.pending);
      when(() => store.get(visible.id)).thenAnswer((_) async => Ok(visible));
      when(() => watcher.retry(visible)).thenAnswer((_) async => Ok(visible));

      final result = await RetrySwapUsecase(
        watcher,
        store,
      ).execute(swap: stale);

      expect((result as Ok).value, same(visible));
      verify(() => watcher.retry(visible)).called(1);
      verifyNever(() => watcher.retry(stale));
    });

    test('never drives a swap hidden from the open view', () async {
      final hidden = chain(network: LiquidNetwork.mainnet, send: 'hidden');
      when(() => store.get(hidden.id)).thenAnswer(
        (_) async => const Err(SwapsUnexpectedFailure('swap not stored')),
      );

      final result = await RetrySwapUsecase(
        watcher,
        store,
      ).execute(swap: hidden);

      expect(result, isA<Err>());
      verifyNever(() => watcher.retry(any()));
    });

    test(
      'a hidden swap is refused even when its id has a visible twin',
      () async {
        final twin = chain(network: BitcoinNetwork.mainnet, send: 'bitcoin');
        final hidden = chain(network: LiquidNetwork.mainnet, send: 'hidden');
        when(() => store.get(hidden.id)).thenAnswer((_) async => Ok(twin));

        final result = await RetrySwapUsecase(
          watcher,
          store,
        ).execute(swap: hidden);

        expect(result, isA<Err>());
        verifyNever(() => watcher.retry(any()));
      },
    );
  });
}
