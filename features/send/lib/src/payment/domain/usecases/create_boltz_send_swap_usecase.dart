import 'package:satoshifier/payment_request.dart';
import 'package:primitives/primitives.dart';
import 'package:send/src/payment/domain/send_source.dart';
import 'package:swaps/swaps.dart';
import 'package:meta/meta.dart';

/// Creates (or reuses the pending) Boltz submarine swap that pays [invoice]
/// from [wallet], on the pair of the wallet's chain. Returns the engine's
/// failure untranslated so the caller can decide on the exchange fallback
/// before mapping it for display.
class CreateBoltzSendSwapUsecase {
  final BoltzSwaps _boltz;

  const CreateBoltzSendSwapUsecase(this._boltz);

  @useResult
  Future<Result<LnSendSwap, SwapsFailure>> execute({
    required SendSource wallet,
    required Bolt11PaymentRequest invoice,
  }) async {
    return wallet.isLiquid
        ? _boltz.createLiquidToLightningSwap(
            walletId: wallet.id,
            invoice: invoice.invoice,
          )
        : _boltz.createBitcoinToLightningSwap(
            walletId: wallet.id,
            invoice: invoice.invoice,
          );
  }
}
