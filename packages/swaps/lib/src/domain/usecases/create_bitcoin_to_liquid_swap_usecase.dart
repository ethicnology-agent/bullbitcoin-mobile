import 'package:primitives/primitives.dart';
import 'package:swaps/src/domain/boltz_swaps.dart';
import 'package:swaps/src/domain/entities/swap.dart';
import 'package:swaps/src/domain/entities/swap_failure.dart';

/// Moves bitcoin to Liquid through a Boltz chain swap.
class CreateBitcoinToLiquidSwapUsecase {
  final BoltzSwaps _boltz;

  const CreateBitcoinToLiquidSwapUsecase(this._boltz);

  Future<Result<ChainSwap, SwapsFailure>> execute({
    required String sendWalletId,
    required int amountSat,
    required ChainSwapDestination destination,
  }) => _boltz.createBitcoinToLiquidSwap(
    sendWalletId: sendWalletId,
    amountSat: amountSat,
    destination: destination,
  );
}
