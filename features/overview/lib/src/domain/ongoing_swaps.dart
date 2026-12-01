import 'package:bull_logger/bull_logger.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart'
    show WalletInventory, WalletInventoryReads;
import 'package:secrets/storage.dart' show InstallationWideStores;
import 'package:swaps/swaps.dart';

/// Reads the swaps Home can show, newest first. A read failure is not evidence
/// that there are no swaps in progress.
///
/// The swap store serves the whole installation. While the installation-wide
/// stores are off (R3), Home lists only the swaps that send from or receive
/// into a wallet the session can read, so it shows nothing of other views.
/// Claims and refunds do not depend on this list: the swap watcher drives
/// every stored swap.
abstract interface class OngoingSwaps {
  factory OngoingSwaps(
    SwapStore store, {
    required WalletInventory inventory,
    required InstallationWideStores installation,
  }) = _OngoingSwaps;

  Future<Result<List<Swap>, OngoingSwapsFailure>> read();
}

sealed class OngoingSwapsFailure extends Failure {
  const OngoingSwapsFailure();
}

final class OngoingSwapsUnavailableFailure extends OngoingSwapsFailure {
  const OngoingSwapsUnavailableFailure();
}

final class _OngoingSwaps implements OngoingSwaps {
  final SwapStore _store;
  final WalletInventory _inventory;
  final InstallationWideStores _installation;

  const _OngoingSwaps(
    this._store, {
    required this._inventory,
    required this._installation,
  });

  @override
  Future<Result<List<Swap>, OngoingSwapsFailure>> read() async {
    switch (await _store.ongoing()) {
      case Ok(:final value):
        final funded = value.where((swap) => !swap.isUnfunded);
        final shown = await _installation.off()
            ? [
                for (final swap in funded)
                  if (await _inventory.readsAnyWallet(swap.walletIds)) swap,
              ]
            : funded.toList();
        return Ok(
          shown..sort((a, b) => b.creationTime.compareTo(a.creationTime)),
        );
      case Err(:final failure):
        log.warning('Ongoing swaps unavailable (${failure.runtimeType})');
        return const Err(OngoingSwapsUnavailableFailure());
    }
  }
}
