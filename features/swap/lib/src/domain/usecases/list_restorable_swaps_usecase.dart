import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart' show WalletInventory;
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
/// no local row names no wallet, so it is listed as it would be in an
/// installation with a single view.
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
    final restored = await _restore.execute();
    if (restored case Err()) return restored;
    final swaps = (restored as Ok<List<RestorableSwap>, SwapsFailure>).value;
    if (!await _installation.off()) return Ok(swaps);
    return Ok([
      for (final restorable in swaps)
        if (await _visible(restorable)) restorable,
    ]);
  }

  Future<bool> _visible(RestorableSwap restorable) async {
    final stored = restorable.stored;
    if (stored == null) return true;
    if (await _reads(stored.walletId)) return true;
    return stored is ChainSwap && await _reads(stored.receiveWalletId);
  }

  Future<bool> _reads(String? walletId) async {
    if (walletId == null) return false;
    return switch (await _inventory.readWallet(walletId)) {
      Ok() => true,
      Err() => false,
    };
  }
}
