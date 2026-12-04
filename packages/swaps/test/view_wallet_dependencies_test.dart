import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/custody.dart';
import 'package:swaps/order_swaps.dart';
import 'package:swaps/src/domain/view_wallet_dependencies.dart';
import 'package:swaps/swaps.dart';

class _Store extends Mock implements SwapStore {}

class _Orders extends Mock implements OrderSwaps {}

void main() {
  late _Store swaps;
  late _Orders orders;
  setUp(() {
    swaps = _Store();
    orders = _Orders();
    when(() => swaps.ongoing()).thenAnswer((_) async => const Ok([]));
    when(() => swaps.all()).thenAnswer((_) async => const Ok([]));
    when(() => orders.getPendingOrders(recoverInterruptedCreations: false))
        .thenAnswer((_) async => const Ok([]));
  });

  Future<CustodyHold> hold(Set<String> wallets, {Set<String>? departing}) =>
      viewWalletDependencies([swaps], orders, wallets, departing ?? wallets);

  test('a pending chain swap blocks only a view holding both sides', () async {
    final swap = Swap.chain(
      id: 'chain',
      keyIndex: 0,
      type: SwapType.bitcoinToLiquid,
      status: SwapStatus.pending,
      network: BitcoinNetwork.testnet,
      creationTime: DateTime.utc(2026),
      sendWalletId: 'source',
      receiveWalletId: 'destination',
      paymentAddress: 'unused',
      paymentAmount: 1000,
    );
    when(() => swaps.ongoing()).thenAnswer((_) async => Ok([swap]));
    when(() => swaps.all()).thenAnswer((_) async => Ok([swap]));
    expect(await hold({'source', 'unrelated'}), CustodyHold.none);
    expect(
      await viewWalletDependencies([swaps], orders, null, {'source'}),
      CustodyHold.held,
    );
    expect(await hold({'destination'}), CustodyHold.none);
    expect(await hold({'source', 'destination'}), CustodyHold.held);
    expect(
      await hold({'source', 'destination'}, departing: {'destination'}),
      CustodyHold.held,
    );
    expect(
      await hold({'source', 'destination', 'other'}, departing: {'other'}),
      CustodyHold.none,
    );
    when(() => swaps.ongoing()).thenAnswer(
      (_) async => Ok([(swap as ChainSwap).copyWith(receiveWalletId: null)]),
    );
    expect(await hold({'source'}), CustodyHold.held);
    final providerCompleted = (swap as ChainSwap).copyWith(
      status: SwapStatus.completed,
    );
    when(() => swaps.all()).thenAnswer((_) async => Ok([providerCompleted]));
    expect(
      await viewWalletDependencies([swaps], orders, null, {'source'}),
      CustodyHold.held,
    );
    final claimed = providerCompleted.copyWith(receiveTxid: 'a' * 64);
    when(() => swaps.all()).thenAnswer((_) async => Ok([claimed]));
    expect(
      await viewWalletDependencies([swaps], orders, null, {'source'}),
      CustodyHold.none,
    );
  });

  test('an order blocks only a view holding all of its wallet sides', () async {
    final order = OrderSwapRecord(
      localId: 'order',
      purpose: OrderSwapPurpose.sendLightning,
      network: LiquidNetwork.testnet,
      inNetwork: OrderSwapNetwork.liquid,
      outNetwork: OrderSwapNetwork.lightning,
      isInAmountFixed: false,
      requestedAmountSat: BigInt.from(1000),
      sourceWalletId: 'source',
      destinationWalletId: 'destination',
      destination: 'unused',
      fallback: 'unused',
      createdAt: DateTime.utc(2026),
      localStatus: OrderSwapLocalStatus.creationUnknown,
    );
    when(() => orders.getPendingOrders(recoverInterruptedCreations: false))
        .thenAnswer((_) async => Ok([order]));
    expect(await hold({'source'}), CustodyHold.none);
    expect(await hold({'destination'}), CustodyHold.none);
    expect(await hold({'source', 'destination'}), CustodyHold.held);
    expect(
      await hold({'source', 'destination'}, departing: {'destination'}),
      CustodyHold.held,
    );
    expect(
      await hold({'source', 'destination', 'other'}, departing: {'other'}),
      CustodyHold.none,
    );
  });

  test('physical deletion sees a pending order until it settles', () async {
    final order = OrderSwapRecord(
      localId: 'pending',
      purpose: OrderSwapPurpose.sendLightning,
      network: LiquidNetwork.testnet,
      inNetwork: OrderSwapNetwork.liquid,
      outNetwork: OrderSwapNetwork.lightning,
      isInAmountFixed: false,
      requestedAmountSat: BigInt.one,
      sourceWalletId: 'source',
      destinationWalletId: 'hidden',
      destination: 'unused',
      fallback: 'unused',
      createdAt: DateTime.utc(2026),
      localStatus: OrderSwapLocalStatus.creationUnknown,
    );
    final pending = [order];
    when(() => orders.getPendingOrders(recoverInterruptedCreations: false))
        .thenAnswer((_) async => Ok(pending));
    expect(
      await viewWalletDependencies([swaps], orders, null, {'source'}),
      CustodyHold.held,
    );
    pending.clear();
    expect(
      await viewWalletDependencies([swaps], orders, null, {'source'}),
      CustodyHold.none,
    );
  });

  test('an unreadable dependency remains unknown', () async {
    when(() => orders.getPendingOrders(recoverInterruptedCreations: false))
        .thenAnswer((_) async => const Err(SwapStorageFailure('unreadable')));
    expect(await hold({'source'}), CustodyHold.unknown);
  });
}
