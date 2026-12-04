import 'package:primitives/primitives.dart';
import 'package:secrets/custody.dart';

import '../orders/domain/order_swaps.dart';
import 'entities/swap.dart';
import 'swap_store.dart';

/// Ongoing swaps and orders whose known wallet sides all belong to the view.
Future<CustodyHold> viewWalletDependencies(
  Iterable<SwapStore> stores,
  OrderSwaps orders,
  Set<String>? visibleWalletIds,
  Set<String> departingWalletIds,
) async {
  for (final store in stores) {
    switch (await (visibleWalletIds == null ? store.all() : store.ongoing())) {
      case Err():
        return CustodyHold.unknown;
      case Ok(:final value):
        for (final swap in value) {
          if (visibleWalletIds == null &&
              swap.status.isTerminal &&
              !swap.hasPendingLockup &&
              swap.nextAction == SwapAction.none) {
            continue;
          }
          final receive = switch (swap) {
            ChainSwap(:final receiveWalletId) => receiveWalletId,
            _ => null,
          };
          if ((visibleWalletIds == null ||
                  (visibleWalletIds.contains(swap.walletId) &&
                      (receive == null ||
                          visibleWalletIds.contains(receive)))) &&
              (departingWalletIds.contains(swap.walletId) ||
                  departingWalletIds.contains(receive))) {
            return CustodyHold.held;
          }
        }
    }
  }
  switch (await orders.getPendingOrders(recoverInterruptedCreations: false)) {
    case Err():
      return CustodyHold.unknown;
    case Ok(:final value):
      for (final order in value) {
        final source = order.sourceWalletId;
        final destination = order.destinationWalletId;
        if ((departingWalletIds.contains(source) ||
                departingWalletIds.contains(destination)) &&
            (visibleWalletIds == null ||
                ((source == null || visibleWalletIds.contains(source)) &&
                    (destination == null ||
                        visibleWalletIds.contains(destination))))) {
          return CustodyHold.held;
        }
      }
  }
  return CustodyHold.none;
}
