import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart' show WalletInventory;
import 'package:secrets/storage.dart' show InstallationWideStores;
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
}
