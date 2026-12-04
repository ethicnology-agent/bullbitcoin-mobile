import 'package:primitives/primitives.dart';
import 'package:swaps/swaps.dart';

/// The provider's restorable swaps, as the open wallet view may see them.
class LoadRestorableSwapsUsecase {
  final SwapRestore _swaps;

  const LoadRestorableSwapsUsecase(this._swaps);

  Future<Result<List<RestorableSwap>, SwapsFailure>> execute() =>
      _swaps.restorableSwaps();
}
