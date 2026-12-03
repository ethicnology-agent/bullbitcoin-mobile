import 'package:primitives/primitives.dart';

import 'entities/restored_swap.dart';
import 'entities/swap.dart';
import 'entities/swap_failure.dart';
import 'view_scoped_swap_store.dart';

/// The engine's provider restore and rescue, internal to the package:
/// consumers reach them only through the view-scoped `SwapRestore` and
/// `SwapRescue` commands of `Swaps`, which filter what the open view may see
/// and supply the wallet authorization a rescue needs.
abstract interface class SwapRescuer {
  /// Provider entries for a rescue key owned by the captured wallet view.
  Future<Result<List<RestoredSwap>, SwapsFailure>> restore({
    SwapViewFilter? view,
  });

  Future<Result<RescueLockupAmounts, SwapsFailure>> rescueLockupAmounts(
    RestoredSwap restored, {
    required SwapViewFilter view,
  });

  /// Stores a restored swap so it is driven again; funds land in
  /// [walletId] on the swap's acting chain. A swap already stored here is
  /// left exactly as it is, whichever wallet view holds it, and returned for
  /// the watcher to re-evaluate. Null when the stored row cannot be read.
  ///
  /// [holds] authorizes every wallet the rescue names: the selected one and,
  /// for a chain claim, the counterpart it picks, chosen only among wallets
  /// [holds] accepts; none there refuses the rescue. [confirm] is asked again,
  /// under the swap's lock right before anything is written, whether those
  /// wallets are still held in the same session; any change refuses it.
  Future<Result<Swap?, SwapsFailure>> rescue(
    RestoredSwap restored, {
    required String walletId,
    required WalletHolding holds,
    required RescueConfirmation confirm,
    int? confirmedLockupSat,
  });
}

/// Whether the session that started a rescue is still open and holds every
/// wallet in the set; an [Err] is a failure, never a no.
typedef RescueConfirmation = Future<Result<bool, SwapsFailure>> Function(
  Set<String> walletIds,
);

/// Whether the caller may use a wallet; an [Err] is a failure, never a no.
typedef WalletHolding = Future<Result<bool, SwapsFailure>> Function(
  String walletId,
);
