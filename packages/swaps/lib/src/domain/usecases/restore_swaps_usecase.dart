import 'package:primitives/primitives.dart';
import 'package:swaps/src/domain/entities/restored_swap.dart';
import 'package:swaps/src/domain/entities/swap.dart';
import 'package:swaps/src/domain/entities/swap_failure.dart';
import 'package:swaps/src/domain/swap_candidates.dart';
import 'package:swaps/src/domain/swap_rescuer.dart';
import 'package:swaps/src/domain/swap_store.dart';
import 'package:swaps/src/domain/view_scoped_swap_store.dart';
import 'package:swaps/src/log.dart';

/// The swaps the provider can restore from our rescue key, each marked
/// against what is stored here.
///
/// A swap's identity is `(network, id)`. [_store] is the view-scoped read and
/// [_stored] lists every stored row, readable or not. A restored swap is
/// listed as stored here only when the open view sees the row of that exact
/// identity; a swap whose row exists but is hidden from the view, or cannot
/// be read, is omitted: listing it would show its id, amount and date, and
/// offering its rescue would touch a row the view does not own. A fresh
/// installation would list it as restorable; that residual difference is
/// documented in the package README.
class RestoreSwapsUsecase {
  final SwapRescuer _resolver;
  final SwapStore _store;
  final SwapCandidates _stored;

  const RestoreSwapsUsecase(this._resolver, this._store, this._stored);

  Future<Result<List<RestorableSwap>, SwapsFailure>> execute({
    SwapViewFilter? view,
  }) async {
    final List<RestoredSwap> restored;
    switch (await _resolver.restore(view: view)) {
      case Ok(:final value):
        restored = value;
      case Err(:final failure):
        return Err(failure);
    }
    final Map<(String, String), Swap> visible;
    switch (await _store.all()) {
      case Ok(:final value):
        visible = {
          for (final swap in value)
            (swap.network.persistenceCode, swap.id): swap,
        };
      case Err(:final failure):
        return Err(failure);
    }
    final Set<(String, String)> stored;
    switch (await _stored.storedIdentities()) {
      case Ok(:final value):
        stored = value;
      case Err(:final failure):
        return Err(failure);
    }
    final result = <RestorableSwap>[];
    for (final swap in restored) {
      final network = swap.storedNetwork?.persistenceCode;
      // Without a known network, any stored row with the id may be it.
      final holders = network == null
          ? {
              for (final identity in stored)
                if (identity.$2 == swap.id) identity,
            }
          : {if (stored.contains((network, swap.id))) (network, swap.id)};
      final local = holders.length == 1 ? visible[holders.single] : null;
      if (holders.isNotEmpty && local == null) continue;
      result.add(
        RestorableSwap(
          swap: swap,
          existsLocally: local != null,
          locallyUnresolved:
              local != null &&
              !local.isLocallySettled(onChainRecoverable: swap.recoverable),
        ),
      );
    }
    for (final r in result) {
      swapsLog.fine(
        'SWAPS: restore ${r.swap.id} ${r.swap.kind.name} '
        'recoverable=${r.swap.recoverable} local=${r.existsLocally} '
        '=> rescuable=${r.isRescuable}',
      );
    }
    await swapsLog.flush();
    return Ok(result);
  }
}
