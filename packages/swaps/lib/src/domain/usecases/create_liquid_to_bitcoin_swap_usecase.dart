import 'package:primitives/primitives.dart';
import 'package:swaps/src/domain/boltz_swaps.dart';
import 'package:swaps/src/domain/entities/swap.dart';
import 'package:swaps/src/domain/entities/swap_failure.dart';

/// Moves Liquid bitcoin to Bitcoin through a Boltz chain swap.
class CreateLiquidToBitcoinSwapUsecase {
  final BoltzSwaps _boltz;

  const CreateLiquidToBitcoinSwapUsecase(this._boltz);

  Future<Result<ChainSwap, SwapsFailure>> execute({
    required String sendWalletId,
    required int amountSat,
    required ChainSwapDestination destination,
    bool Function()? isCurrent,
  }) => _boltz.createLiquidToBitcoinSwap(
    sendWalletId: sendWalletId,
    amountSat: amountSat,
    destination: destination,
    isCurrent: isCurrent,
  );
}
