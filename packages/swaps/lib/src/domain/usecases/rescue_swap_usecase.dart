import 'package:primitives/primitives.dart';
import 'package:swaps/src/domain/entities/restored_swap.dart';
import 'package:swaps/src/domain/entities/swap.dart';
import 'package:swaps/src/domain/entities/swap_failure.dart';
import 'package:swaps/src/domain/swap_resolver.dart';
import 'package:swaps/src/domain/swap_store.dart';
import 'package:swaps/src/domain/swap_watcher.dart';
import 'package:swaps/src/domain/swaps_view_scope.dart';
import 'package:swaps/src/domain/view_scoped_swap_store.dart';

/// Re-materialises a restored swap and immediately hands it to the watcher
/// so the pending claim or refund is driven without waiting for the next
/// launch.
///
/// The rescue pays only into a wallet the open view holds, and returns the
/// swap through the view-scoped [SwapStore].
class RescueSwapUsecase {
  final SwapResolver _resolver;
  final SwapStore _store;
  final SwapWatcher _swapWatcher;
  final SwapsViewScope _views;

  const RescueSwapUsecase(
    this._resolver,
    this._store,
    this._swapWatcher,
    this._views,
  );

  Future<Result<Swap, SwapsFailure>> execute({
    required RestoredSwap restored,
    required String selectedWalletId,
  }) async {
    final held = switch (await SwapViewFilter.open(_views)) {
      Ok(value: final filter) => await filter.holds(selectedWalletId),
      Err(:final failure) => Err<bool, SwapsFailure>(failure),
    };
    switch (held) {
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
    );
    final Swap swap;
    switch (rescued) {
      case Ok(:final value):
        swap = value;
      case Err():
        return rescued;
    }
    _swapWatcher.ensureRunning();
    await _swapWatcher.processSwap(swap);
    return _store.get(swap.id);
  }
}
