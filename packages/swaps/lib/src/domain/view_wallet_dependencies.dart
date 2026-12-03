import 'package:primitives/primitives.dart';
import 'package:secrets/custody.dart';

import '../orders/domain/order_swaps.dart';
import 'entities/swap.dart';
import 'swap_store.dart';

/// Ongoing swaps and orders whose known wallet sides all belong to the view.
Future<CustodyHold> viewWalletDependencies(
  Iterable<SwapStore> stores,
  OrderSwaps orders,
  Set<String> walletIds,
) async {
  for (final store in stores) {
    switch (await store.ongoing()) {
      case Err():
        return CustodyHold.unknown;
      case Ok(:final value):
        for (final swap in value) {
          final receive = switch (swap) {
            ChainSwap(:final receiveWalletId) => receiveWalletId,
            _ => null,
          };
          if (walletIds.contains(swap.walletId) &&
              (receive == null || walletIds.contains(receive))) {
            return CustodyHold.held;
          }
        }
    }
  }
  switch (await orders.getPendingOrders()) {
    case Err():
      return CustodyHold.unknown;
    case Ok(:final value):
      for (final order in value) {
        final source = order.sourceWalletId;
        final destination = order.destinationWalletId;
        if ((source != null || destination != null) &&
            (source == null || walletIds.contains(source)) &&
            (destination == null || walletIds.contains(destination))) {
          return CustodyHold.held;
        }
      }
  }
  return CustodyHold.none;
}
