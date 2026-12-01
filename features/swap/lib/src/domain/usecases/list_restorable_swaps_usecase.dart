import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart'
    show WalletInventory, WalletInventoryReads;
import 'package:secrets/storage.dart' show InstallationWideStores;
import 'package:swaps/swaps.dart';

/// The swaps the provider can restore from the installation's rescue key,
/// as this session may see them.
///
/// Restore and rescue stay available in every build: a swap missing from the
/// local store must stay recoverable, and a PIN cannot be removed in a build
/// with multiple views. While the installation-wide stores are off (R3), a
/// swap whose local row belongs to wallets the session cannot read is left
/// out; the swap watcher keeps driving that row's claim or refund. A swap with
/// no local row names no wallet: it is listed only while its funds are still
/// locked, so it can be rescued into a wallet of this session, and resolved
/// history is not listed. Every view shares one rescue key, so such a swap may
/// belong to another view; see the README.
class ListRestorableSwapsUsecase {
  final RestoreSwapsUsecase _restore;
  final WalletInventory _inventory;
  final InstallationWideStores _installation;

  const ListRestorableSwapsUsecase(
    this._restore,
    this._inventory,
    this._installation,
  );

  Future<Result<List<RestorableSwap>, SwapsFailure>> execute() async {
    final List<RestorableSwap> swaps;
    switch (await _restore.execute()) {
      case Ok(:final value):
        swaps = value;
      case Err(:final failure):
        return Err(failure);
    }
    if (!await _installation.off()) return Ok(swaps);
    return Ok([
      for (final restorable in swaps)
        if (await _visible(restorable)) restorable,
    ]);
  }

  Future<bool> _visible(RestorableSwap restorable) async =>
      switch (restorable.stored) {
        null => restorable.isRescuable,
        final stored => await _inventory.readsAnyWallet(stored.walletIds),
      };
}
