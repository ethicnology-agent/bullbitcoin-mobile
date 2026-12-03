import 'package:primitives/primitives.dart';
import 'package:swaps/order_swaps.dart';
import 'package:swaps/swaps.dart';

class RetryOngoingSwapsUsecase {
  final Future<Result<void, SwapsFailure>> Function() _refresh;

  const RetryOngoingSwapsUsecase(this._refresh);

  Future<Result<void, SwapFailure>> execute() async =>
      (await _refresh()).mapErr<SwapFailure>(
        (failure) => SwapUnexpectedFailure(failure.logMessage),
      );
}
