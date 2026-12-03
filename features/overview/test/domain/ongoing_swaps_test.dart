import 'package:flutter_test/flutter_test.dart';
import 'package:overview/overview.dart';
import 'package:primitives/primitives.dart';
import 'package:swaps/swaps.dart';
import 'package:swaps/testing.dart';

/// Every stored swap, as the engine's watcher reads them.
final class _Stored implements SwapStore {
  final List<Swap> swaps;

  const _Stored(this.swaps);

  @override
  Future<Result<List<Swap>, SwapsFailure>> ongoing({String? walletId}) async =>
      Ok(swaps);

  @override
  Future<Result<List<Swap>, SwapsFailure>> all({String? walletId}) async =>
      Ok(swaps);

  @override
  Future<Result<Swap?, SwapsFailure>> byTxId(String txId) =>
      throw UnimplementedError();

  @override
  Future<Result<Swap, SwapsFailure>> get(String swapId) =>
      throw UnimplementedError();

  @override
  Stream<Result<Swap, SwapsFailure>> watch(String swapId) =>
      throw UnimplementedError();
}

Swap _transfer(String id, {required String receive, required int day}) =>
    Swap.chain(
      id: id,
      keyIndex: 0,
      type: SwapType.liquidToBitcoin,
      status: SwapStatus.pending,
      network: LiquidNetwork.mainnet,
      creationTime: DateTime(2026, 12, day),
      sendWalletId: 'liquid',
      receiveWalletId: receive,
      paymentAddress: 'lq1lockup',
      paymentAmount: 100000,
      sendTxid: 'lockup-$id',
    );

void main() {
  final older = _transfer('older', receive: 'bitcoin', day: 1);
  final hidden = _transfer('hidden', receive: 'hidden-bitcoin', day: 2);
  final newer = _transfer('newer', receive: 'bitcoin', day: 3);

  test('Home lists only the swaps the open view may see', () async {
    final swaps = OngoingSwaps(
      viewScopedSwapStoreForTesting(
        _Stored([older, hidden, newer]),
        FakeSwapsViewScope(wallets: {'liquid', 'bitcoin'}),
      ),
    );

    final result = await swaps.read();

    expect(
      (result as Ok<List<Swap>, OngoingSwapsFailure>).value.map((s) => s.id),
      ['newer', 'older'],
    );
  });

  test('an unreadable view is unavailable, never an empty list', () async {
    final swaps = OngoingSwaps(
      viewScopedSwapStoreForTesting(
        _Stored([older]),
        FakeSwapsViewScope(failure: const SwapsStorageFailure()),
      ),
    );

    expect(
      (await swaps.read() as Err).failure,
      isA<OngoingSwapsUnavailableFailure>(),
    );
  });
}
