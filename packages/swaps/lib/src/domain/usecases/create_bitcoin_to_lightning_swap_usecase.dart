import 'package:primitives/primitives.dart';
import 'package:swaps/src/domain/boltz_swaps.dart';
import 'package:swaps/src/domain/entities/swap.dart';
import 'package:swaps/src/domain/entities/swap_failure.dart';

/// Pays a Lightning invoice from a Bitcoin wallet through Boltz.
class CreateBitcoinToLightningSwapUsecase {
  final BoltzSwaps _boltz;

  const CreateBitcoinToLightningSwapUsecase(this._boltz);

  Future<Result<LnSendSwap, SwapsFailure>> execute({
    required String walletId,
    required String invoice,
  }) =>
      _boltz.createBitcoinToLightningSwap(walletId: walletId, invoice: invoice);
}
