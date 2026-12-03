import 'package:bull_logger/bull_logger.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/custody.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart';
import 'package:swaps/order_swaps.dart';
import 'package:swaps/swaps.dart';

import 'wallet_details_failure.dart';

/// Deletes one non-default wallet from the view in use, fail-closed: every
/// check that cannot prove the removal safe refuses it. The checks read only
/// what this view can see, so the outcome is the same whether or not another
/// view lists the wallet. The native store, the seed and the signer-device
/// association are deleted later, by the custody coordinator, once nothing in
/// any view or owner holds them any more.
class DeleteWalletUsecase {
  final SecretsInventory _inventory;
  final SwapStore _swaps;
  final OrderSwaps _orders;
  final SeedReferences _references;
  final Secrets _secrets;

  const DeleteWalletUsecase({
    required this._inventory,
    required this._swaps,
    required this._orders,
    required this._references,
    required this._secrets,
  });

  @useResult
  Future<Result<void, WalletDetailsFailure>> execute(String walletId) async {
    final session = _inventory.foregroundSession.capture();
    if (session == null) {
      return const Err(WalletDetailsUnavailableFailure('session'));
    }
    // An Exchange order in flight would be stranded with its wallet.
    switch (await _orders.getPendingOrders()) {
      case Ok(:final value)
          when value.any(
            (order) =>
                order.sourceWalletId == walletId ||
                order.destinationWalletId == walletId,
          ):
        return const Err(WalletDetailsOngoingSwapsFailure());
      case Err(:final failure):
        return Err(
          WalletDetailsUnavailableFailure(
            'pending order check: ${failure.runtimeType}',
          ),
        );
      case Ok():
    }

    final WalletRegistration wallet;
    switch (await _inventory.readWallet(walletId)) {
      case Ok(:final value):
        wallet = value;
      case Err(failure: WalletRegistrationNotFoundFailure()):
        return const Err(WalletDetailsNotFoundFailure());
      case Err(:final failure):
        return Err(WalletDetailsUnavailableFailure('${failure.runtimeType}'));
    }
    if (wallet.isDefault) return const Err(WalletDetailsDefaultFailure());

    switch (await _swaps.ongoing(walletId: walletId)) {
      case Ok(:final value) when value.isNotEmpty:
        return const Err(WalletDetailsOngoingSwapsFailure());
      case Err(:final failure):
        log.warning('Wallet delete failed stage=swap reason=storage');
        return Err(
          WalletDetailsUnavailableFailure(
            'ongoing swap check: ${failure.runtimeType}',
          ),
        );
      case Ok():
    }

    if (await _inventory.removeWallet(walletId, session: session) case Err()) {
      log.severe(
        message: 'Wallet delete failed reason=storage',
        error: 'storage',
        trace: StackTrace.empty,
      );
      return const Err(WalletDetailsUnavailableFailure('inventory'));
    }
    log.fine('Wallet deleted outcome=ok');
    // Best effort: what cannot go now stays recorded and goes on a later
    // unlock; the removal the user asked for is done either way.
    if (await _references.completeDeletions(_secrets) case Err()) {
      log.warning('Wallet cleanup deferred reason=unavailable');
    }
    return const Ok(null);
  }
}
