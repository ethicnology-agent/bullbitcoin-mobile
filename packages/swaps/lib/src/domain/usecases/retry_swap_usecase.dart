import 'package:primitives/primitives.dart';
import 'package:swaps/src/domain/entities/swap.dart';
import 'package:swaps/src/domain/entities/swap_failure.dart';
import 'package:swaps/src/domain/swap_store.dart';
import 'package:swaps/src/domain/swap_watcher.dart';
import 'package:swaps/src/util.dart' show SwapsException;

/// User-triggered "retry now" for a swap whose claim or refund never
/// landed: the script path only, without the provider, queued behind any
/// action the watcher is already running for the swap.
///
/// Only a swap the open view may see is retried: [SwapStore] is the
/// view-scoped read, so a hidden swap fails exactly as one not stored. The
/// watcher drives the swap that read authorizes, never the caller's object:
/// a caller holding a hidden swap that shares its id with a visible one on
/// the other chain is refused rather than retried.
class RetrySwapUsecase {
  final SwapWatcher _swapWatcher;
  final SwapStore _store;

  const RetrySwapUsecase(this._swapWatcher, this._store);

  Future<Result<Swap, SwapsFailure>> execute({required Swap swap}) async {
    switch (await _store.get(swap.id)) {
      case Ok(value: final authorized) when authorized.network == swap.network:
        return _swapWatcher.retry(authorized);
      case Ok():
        return Err(
          classifySwapsFailure(SwapsException('swap ${swap.id} not stored')),
        );
      case Err(:final failure):
        return Err(failure);
    }
  }
}
