import 'package:primitives/primitives.dart';
import 'package:swaps/src/domain/entities/swap.dart';
import 'package:swaps/src/domain/entities/swap_failure.dart';
import 'package:swaps/src/domain/swap_resolver.dart';
import 'package:swaps/src/log.dart';

/// Records our broadcast lockup and logs any receipt failure.
class RecordSwapLockupUsecase {
  final SwapLockupRecorder _resolver;

  const RecordSwapLockupUsecase(this._resolver);

  Future<Result<Swap, SwapsFailure>> execute({
    required String swapId,
    required String txid,
    int? lockupFeeSat,
  }) async {
    final recorded = await _resolver.recordLockup(
      swapId: swapId,
      txid: txid,
      lockupFeeSat: lockupFeeSat,
    );
    switch (recorded) {
      case Ok():
        break;
      case Err(:final failure):
        swapsLog.severe(
          'SWAPS: a broadcast lockup was not recorded',
          error: failure.runtimeType,
        );
        await swapsLog.flush();
    }
    return recorded;
  }
}
