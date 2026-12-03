import 'package:primitives/primitives.dart';
import 'package:swaps/src/domain/entities/swap.dart';
import 'package:swaps/src/domain/entities/swap_failure.dart';
import 'package:swaps/src/domain/swap_store.dart';
import 'package:swaps/src/domain/swap_watcher.dart';

/// User-triggered "retry now" for a swap whose claim or refund never
/// landed: the script path only, without the provider, queued behind any
/// action the watcher is already running for the swap.
///
/// Only a swap the open view may see is retried: [SwapStore] is the
/// view-scoped read, so a hidden swap fails exactly as one not stored.
class RetrySwapUsecase {
  final SwapWatcher _swapWatcher;
  final SwapStore _store;

  const RetrySwapUsecase(this._swapWatcher, this._store);

  Future<Result<Swap, SwapsFailure>> execute({required Swap swap}) async {
    switch (await _store.get(swap.id)) {
      case Ok():
        return _swapWatcher.retry(swap);
      case Err(:final failure):
        return Err(failure);
    }
  }
}
