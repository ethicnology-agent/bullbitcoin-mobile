import 'package:primitives/primitives.dart';
import 'package:swaps/src/domain/boltz_swaps.dart';
import 'package:swaps/src/domain/entities/swap.dart';
import 'package:swaps/src/domain/entities/swap_failure.dart';

/// Receives a Lightning payment into a Bitcoin wallet through Boltz.
class CreateLightningToBitcoinSwapUsecase {
  final BoltzSwaps _boltz;

  const CreateLightningToBitcoinSwapUsecase(this._boltz);

  Future<Result<LnReceiveSwap, SwapsFailure>> execute({
    required String walletId,
    required int amountSat,
    String? description,
  }) => _boltz.createLightningToBitcoinSwap(
    walletId: walletId,
    amountSat: amountSat,
    description: description,
  );
}
