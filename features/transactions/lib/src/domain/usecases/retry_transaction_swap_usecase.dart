import 'package:bull_logger/bull_logger.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';
import 'package:swaps/swaps.dart';

import '../transaction_failure.dart';

class RetryTransactionSwapUsecase {
  final Future<Result<Swap, SwapsFailure>> Function({required Swap swap})
  _retry;

  const RetryTransactionSwapUsecase(this._retry);

  @useResult
  Future<Result<Swap, TransactionFailure>> execute(Swap swap) async =>
      (await _retry(swap: swap)).mapErr<TransactionFailure>((failure) {
        log.warning(
          'Transaction details swap retry failed: ${failure.runtimeType}',
        );
        return TransactionSwapRetryFailure(failure.logMessage);
      });
}
