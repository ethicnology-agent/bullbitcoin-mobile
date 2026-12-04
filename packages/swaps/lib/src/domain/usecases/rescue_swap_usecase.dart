import 'package:primitives/primitives.dart';
import 'package:swaps/src/domain/entities/restored_swap.dart';
import 'package:swaps/src/domain/entities/swap.dart';
import 'package:swaps/src/domain/entities/swap_failure.dart';
import 'package:swaps/src/domain/swap_rescuer.dart';
import 'package:swaps/src/domain/swap_watcher.dart';
import 'package:swaps/src/domain/swaps_view_scope.dart';
import 'package:swaps/src/domain/view_scoped_swap_store.dart';

/// Re-materialises a restored swap and immediately hands it to the watcher
/// so the pending claim or refund is driven without waiting for the next
/// launch.
///
/// The rescue pays only into a wallet the open view holds. A swap already
/// stored keeps its original wallets. Only a visible stored swap is
/// handed to the watcher.
class RescueSwapUsecase {
  final SwapRescuer _resolver;
  final SwapWatcher _swapWatcher;
  final SwapsViewScope _views;

  const RescueSwapUsecase(this._resolver, this._swapWatcher, this._views);

  Future<Result<void, SwapsFailure>> execute({
    required RestoredSwap restored,
    required String selectedWalletId,
    SwapViewFilter? issuedFor,
    int? confirmedLockupSat,
  }) async {
    final SwapViewFilter view;
    switch (await SwapViewFilter.open(_views)) {
      case Ok(:final value):
        view = value;
      case Err(:final failure):
        return Err(failure);
    }
    if (issuedFor != null &&
        (!issuedFor.isCurrent || issuedFor.viewId != view.viewId)) {
      return const Err(SwapsAuthorizationFailure());
    }
    switch (await view.holds(selectedWalletId)) {
      case Ok(value: true):
        break;
      case Ok():
        return const Err(
          SwapsUnexpectedFailure('rescue wallet is not in the open view'),
        );
      case Err(:final failure):
        return Err(failure);
    }
    final rescued = await _resolver.rescue(
      restored,
      walletId: selectedWalletId,
      holds: view.holds,
      confirm: (walletIds) => _confirm(view, walletIds),
      confirmedLockupSat: confirmedLockupSat,
    );
    final Swap? swap;
    switch (rescued) {
      case Ok(:final value):
        swap = value;
      case Err(:final failure):
        return Err(failure);
    }
    if (swap == null) return const Err(SwapsAuthorizationFailure());
    switch (await SwapViewFilter.open(_views)) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: final current):
        if (!view.isCurrent || current.viewId != view.viewId) {
          return const Err(SwapsAuthorizationFailure());
        }
        switch (await current.shows(swap)) {
          case Ok(value: true) when current.isCurrent:
            _swapWatcher.ensureRunning();
            return _swapWatcher.reevaluate(swap, funds: restored);
          case Ok():
            return const Err(SwapsAuthorizationFailure());
          case Err(:final failure):
            return Err(failure);
        }
    }
  }

  /// Asked right before the rescue writes: the view captured at the start is
  /// still the open one and, read afresh, holds every wallet in [walletIds].
  Future<Result<bool, SwapsFailure>> _confirm(
    SwapViewFilter captured,
    Set<String> walletIds,
  ) async {
    final SwapViewFilter now;
    switch (await SwapViewFilter.open(_views)) {
      case Ok(:final value):
        now = value;
      case Err(:final failure):
        return Err(failure);
    }
    if (!captured.isCurrent || now.viewId != captured.viewId) {
      return const Ok(false);
    }
    for (final walletId in walletIds) {
      switch (await now.holds(walletId)) {
        case Ok(value: true):
          continue;
        case Ok():
          return const Ok(false);
        case Err(:final failure):
          return Err(failure);
      }
    }
    return Ok(captured.isCurrent && now.isCurrent);
  }
}
