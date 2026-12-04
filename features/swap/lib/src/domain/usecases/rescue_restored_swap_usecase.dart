import 'package:primitives/primitives.dart';
import 'package:swaps/swaps.dart';

/// Rescues a restored swap into a wallet of the open wallet view.
class RescueRestoredSwapUsecase {
  final SwapRescue _swaps;

  const RescueRestoredSwapUsecase(this._swaps);

  Future<Result<void, SwapsFailure>> execute({
    required RestoredSwap restored,
    required String selectedWalletId,
    int? confirmedLockupSat,
  }) => _swaps.rescueSwap(
    restored: restored,
    selectedWalletId: selectedWalletId,
    confirmedLockupSat: confirmedLockupSat,
  );
}
