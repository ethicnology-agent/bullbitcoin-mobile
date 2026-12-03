import 'package:primitives/primitives.dart';
import 'package:swaps/swaps.dart';

class GetRescueLockupAmountsUsecase {
  final SwapRescue _resolver;

  const GetRescueLockupAmountsUsecase(this._resolver);

  Future<Result<RescueLockupAmounts, SwapsFailure>> execute(
    RestoredSwap restored,
  ) => _resolver.rescueLockupAmounts(restored);
}
