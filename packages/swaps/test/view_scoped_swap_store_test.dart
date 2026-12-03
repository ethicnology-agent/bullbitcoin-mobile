import 'dart:async';

import 'package:mocktail/mocktail.dart';
import 'package:primitives/primitives.dart';
import 'package:swaps/src/domain/view_scoped_swap_store.dart';
import 'package:swaps/swaps.dart';
import 'package:swaps/testing.dart';
import 'package:test/test.dart';

/// Every stored swap, unscoped: what the engine and its watcher read.
final class _Stored implements SwapStore {
  final List<Swap> swaps;
  final StreamController<Swap> updates = StreamController.broadcast();

  _Stored(this.swaps);

  @override
  Future<Result<Swap, SwapsFailure>> get(String swapId) async {
    for (final swap in swaps) {
      if (swap.id == swapId) return Ok(swap);
    }
    return Err(classifySwapsFailure(SwapsException('swap $swapId not stored')));
  }

  @override
  Stream<Swap> watch(String swapId) =>
      updates.stream.where((swap) => swap.id == swapId);

  @override
  Future<Result<List<Swap>, SwapsFailure>> all({String? walletId}) async => Ok([
    for (final swap in swaps)
      if (walletId == null || swap.walletIds.contains(walletId)) swap,
  ]);

  @override
  Future<Result<Swap?, SwapsFailure>> byTxId(String txId) async =>
      Ok(swaps.where((swap) => swap.sendTxId == txId).firstOrNull);

  @override
  Future<Result<List<Swap>, SwapsFailure>> ongoing({String? walletId}) =>
      all(walletId: walletId);
}

class _Resolver extends Mock implements SwapResolver {}

RestoredSwap _restored(String id) => RestoredSwap(
  id: id,
  kind: RestoredSwapKind.crossChain,
  status: SwapStatus.refundable,
  recoverable: true,
  amountSat: 100000,
  createdAt: DateTime(2026, 12),
  fromAsset: 'L-BTC',
  toAsset: 'BTC',
);

Swap _chain(String id, {required String send, String? receive}) => Swap.chain(
  id: id,
  keyIndex: 0,
  type: SwapType.liquidToBitcoin,
  status: SwapStatus.pending,
  network: LiquidNetwork.mainnet,
  creationTime: DateTime(2026, 12),
  sendWalletId: send,
  receiveWalletId: receive,
  paymentAddress: 'lq1lockup',
  paymentAmount: 100000,
  sendTxid: 'tx-$id',
);

Swap _lnSend(String id, {required String send}) => Swap.lnSend(
  id: id,
  keyIndex: 0,
  type: SwapType.liquidToLightning,
  status: SwapStatus.pending,
  network: LiquidNetwork.mainnet,
  creationTime: DateTime(2026, 12),
  sendWalletId: send,
  invoice: 'lnbc1',
  paymentAddress: 'lq1lockup',
  paymentAmount: 1000,
  sendTxid: 'tx-$id',
);

Swap _lnReceive(String id, {required String receive}) => Swap.lnReceive(
  id: id,
  keyIndex: 0,
  type: SwapType.lightningToLiquid,
  status: SwapStatus.pending,
  network: LiquidNetwork.mainnet,
  creationTime: DateTime(2026, 12),
  receiveWalletId: receive,
  invoice: 'lnbc1',
);

void main() {
  late _Stored stored;
  late FakeSwapsViewScope views;
  late SwapStore store;

  final internal = _chain('internal', send: 'liquid', receive: 'bitcoin');
  final crossView = _chain('crossview', send: 'liquid', receive: 'hidden');
  final external = _chain('external', send: 'liquid');
  final paid = _lnSend('paid', send: 'liquid');
  final received = _lnReceive('received', receive: 'bitcoin');
  final hiddenOnly = _lnReceive('hiddenonly', receive: 'hidden');
  final unlinked = _lnSend('unlinked', send: '');

  setUp(() {
    stored = _Stored([
      internal,
      crossView,
      external,
      paid,
      received,
      hiddenOnly,
      unlinked,
    ]);
    views = FakeSwapsViewScope(wallets: {'liquid', 'bitcoin'});
    store = ViewScopedSwapStore(stored, views);
  });

  tearDown(() => stored.updates.close());

  List<String> ids(Result<List<Swap>, SwapsFailure> result) => [
    for (final swap in (result as Ok<List<Swap>, SwapsFailure>).value) swap.id,
  ];

  group('lists', () {
    test('show a swap only when the view holds every wallet it moves', () {
      // The optional receiving side of an external chain swap is ignored; a
      // missing link hides the swap.
      for (final read in [store.all, store.ongoing]) {
        expect(
          read().then(ids),
          completion(['internal', 'external', 'paid', 'received']),
        );
      }
    });

    test('a wallet filter never reaches a swap with a hidden side', () async {
      expect(ids(await store.all(walletId: 'liquid')), [
        'internal',
        'external',
        'paid',
      ]);
      expect(ids(await store.ongoing(walletId: 'hidden')), isEmpty);
    });

    test('an unreadable view is a failure, never an empty list', () async {
      views.failure = const SwapsStorageFailure();

      expect((await store.all() as Err).failure, isA<SwapsStorageFailure>());
      expect(
        (await store.ongoing() as Err).failure,
        isA<SwapsStorageFailure>(),
      );
      // Hiding deletes nothing.
      expect(stored.swaps, hasLength(7));
    });
  });

  group('direct reads', () {
    test('a hidden swap by id fails as one that is not stored', () async {
      final hidden = await store.get('crossview');
      final missing = await store.get('neverstored');

      expect((await store.get('internal') as Ok).value, internal);
      final hiddenFailure = (hidden as Err).failure;
      final missingFailure = (missing as Err).failure;
      expect(hiddenFailure.runtimeType, missingFailure.runtimeType);
      expect(
        hiddenFailure.logMessage,
        missingFailure.logMessage?.replaceAll('neverstored', 'crossview'),
      );
    });

    test('a hidden swap by transaction reads as none', () async {
      expect((await store.byTxId('tx-internal') as Ok).value, internal);
      expect((await store.byTxId('tx-crossview') as Ok).value, isNull);
      expect((await store.byTxId('tx-unlinked') as Ok).value, isNull);
    });

    test('an unreadable view fails the direct reads', () async {
      views.failure = const SwapsStorageFailure();

      expect(
        (await store.get('internal') as Err).failure,
        isA<SwapsStorageFailure>(),
      );
      expect(
        (await store.byTxId('tx-internal') as Err).failure,
        isA<SwapsStorageFailure>(),
      );
    });

    test('a wallet leaving the view hides its swaps from then on', () async {
      expect(await store.get('paid'), isA<Ok>());
      views.wallets = {'bitcoin'};
      expect(await store.get('paid'), isA<Err>());
    });
  });

  group('watch', () {
    test('forwards a visible swap and stays silent on a hidden one', () async {
      final seen = <String>[];
      final subscription = store
          .watch('internal')
          .listen((s) => seen.add(s.id));
      final hidden = store.watch('crossview').listen((s) => seen.add(s.id));
      addTearDown(subscription.cancel);
      addTearDown(hidden.cancel);

      stored.updates
        ..add(crossView)
        ..add(internal);
      await pumpEventQueue();

      expect(seen, ['internal']);
    });

    test('an unreadable view ends in a failure', () async {
      views.failure = const SwapsStorageFailure();
      final errors = <Object>[];
      final subscription = store
          .watch('internal')
          .listen((_) {}, onError: errors.add);
      addTearDown(subscription.cancel);

      stored.updates.add(internal);
      await pumpEventQueue();

      expect(errors.single, isA<SwapsStorageFailure>());
    });
  });
  test('restore marks a hidden swap as never stored here', () async {
    final resolver = _Resolver();
    when(resolver.restore).thenAnswer(
      (_) async => Ok([_restored('internal'), _restored('crossview')]),
    );

    final result = await RestoreSwapsUsecase(resolver, store).execute();

    final restorable = (result as Ok<List<RestorableSwap>, SwapsFailure>).value;
    expect(restorable.map((r) => r.existsLocally), [true, false]);
  });
}
