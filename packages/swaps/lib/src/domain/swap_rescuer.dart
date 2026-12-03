import 'package:primitives/primitives.dart';

import 'entities/restored_swap.dart';
import 'entities/swap.dart';
import 'entities/swap_failure.dart';

/// The engine's rescue, internal to the package: consumers rescue through
/// the view-scoped `SwapRescue` command of `Swaps`, which supplies the
/// wallet authorization this needs.
abstract interface class SwapRescuer {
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
