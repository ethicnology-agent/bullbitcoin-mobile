import 'package:swaps/swaps.dart';
import 'package:primitives/primitives.dart';
import 'package:transactions/src/domain/transaction_failure.dart';
import 'package:bull_logger/bull_logger.dart';
import 'package:meta/meta.dart';

import 'check_swap_opened_usecase.dart';

/// Reads the swap behind a transaction, mapping the engine's failure into the
/// transactions family.
class GetTransactionSwapUsecase {
  final GetSwapUsecase _getSwapUsecase;
  final CheckSwapOpenedUsecase _opened;

  const GetTransactionSwapUsecase(this._getSwapUsecase, this._opened);

  @useResult
  Future<Result<Swap, TransactionFailure>> execute(String swapId) async {
    switch (await _getSwapUsecase.execute(swapId: swapId)) {
      case Ok(:final value):
        if (!await _opened.execute(value)) {
          return const Err(
            TransactionSwapUnavailableFailure('swap outside the opened views'),
          );
        }
        return Ok(value);
      case Err(:final failure):
        log.warning(
          'Swap of a transaction not loaded (${failure.runtimeType})',
        );
        return Err(
          TransactionSwapUnavailableFailure(
            'getSwap failed: ${failure.runtimeType}',
          ),
        );
    }
  }
}
