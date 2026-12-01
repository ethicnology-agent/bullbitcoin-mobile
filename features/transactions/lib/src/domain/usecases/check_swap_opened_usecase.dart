import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart' show WalletInventory;
import 'package:secrets/storage.dart' show InstallationWideStores;
import 'package:swaps/order_swaps.dart';
import 'package:swaps/swaps.dart';

/// Whether the session may see a swap's details (R3). The swap store serves
/// the whole installation; while the installation-wide stores are off, only a
/// swap that sends from or receives into a wallet the session reads is shown.
/// Its claim or refund never depends on this: the swap watcher drives every
/// stored swap, and the retry in the details stays for the swaps shown.
class CheckSwapOpenedUsecase {
  final WalletInventory _inventory;
  final InstallationWideStores _installation;

  const CheckSwapOpenedUsecase(this._inventory, this._installation);

  Future<bool> execute(Swap swap) async {
    if (!await _installation.off()) return true;
    if (await _inventory.readWallet(swap.walletId) case Ok()) return true;
    if (swap case ChainSwap(:final receiveWalletId?)) {
      if (await _inventory.readWallet(receiveWalletId) case Ok()) return true;
    }
    return false;
  }

  /// The swaps of [swaps] the session may see, in order.
  Future<List<Swap>> visible(List<Swap> swaps) async {
    if (!await _installation.off()) return swaps;
    return [
      for (final swap in swaps)
        if (await _reads(swap.walletId) ||
            swap is ChainSwap && await _reads(swap.receiveWalletId))
          swap,
    ];
  }

  /// The order swaps of [records] that move funds of a wallet the session
  /// reads, in order.
  Future<List<OrderSwapRecord>> visibleOrders(
    List<OrderSwapRecord> records,
  ) async {
    if (!await _installation.off()) return records;
    return [
      for (final record in records)
        if (await _reads(record.sourceWalletId) ||
            await _reads(record.destinationWalletId))
          record,
    ];
  }

  Future<bool> _reads(String? walletId) async {
    if (walletId == null) return false;
    return switch (await _inventory.readWallet(walletId)) {
      Ok() => true,
      Err() => false,
    };
  }
}
