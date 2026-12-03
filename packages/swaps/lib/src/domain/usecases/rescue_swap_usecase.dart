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
/// stored is left as it is, whichever view holds it, and the outcome is the
/// same success either way: nothing about another view's swap is returned.
class RescueSwapUsecase {
  final SwapRescuer _resolver;
  final SwapWatcher _swapWatcher;
  final SwapsViewScope _views;

  const RescueSwapUsecase(this._resolver, this._swapWatcher, this._views);

  Future<Result<void, SwapsFailure>> execute({
    required RestoredSwap restored,
    required String selectedWalletId,
  }) async {
    final SwapViewFilter view;
    switch (await SwapViewFilter.open(_views)) {
      case Ok(:final value):
        view = value;
      case Err(:final failure):
        return Err(failure);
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
    );
    final Swap? swap;
    switch (rescued) {
      case Ok(:final value):
        swap = value;
      case Err(:final failure):
        return Err(failure);
    }
    _swapWatcher.ensureRunning();
    if (swap == null) return const Ok(null);
    return switch (await view.shows(swap)) {
      Ok(value: true) => _swapWatcher.reevaluate(swap, funds: restored),
      Ok() => const Ok(null),
      Err(:final failure) => Err(failure),
    };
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
    return const Ok(true);
  }
}
