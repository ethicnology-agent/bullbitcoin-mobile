import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:swap_feature/src/domain/usecases/rescue_restored_swap_usecase.dart';
import 'package:swaps/swaps.dart';

final class _Rescue implements SwapRescue {
  final Result<void, SwapsFailure> outcome;
  final calls = <(String, String)>[];

  _Rescue(this.outcome);

  @override
  Future<Result<RescueLockupAmounts, SwapsFailure>> rescueLockupAmounts(
    RestoredSwap restored,
  ) async => const Ok(RescueLockupAmounts());

  @override
  Future<Result<void, SwapsFailure>> rescueSwap({
    required RestoredSwap restored,
    required String selectedWalletId,
    int? confirmedLockupSat,
  }) async {
    calls.add((restored.id, selectedWalletId));
    return outcome;
  }
}

final _restored = RestoredSwap(
  id: 'restored-1',
  kind: RestoredSwapKind.crossChain,
  status: SwapStatus.refundable,
  recoverable: true,
  amountSat: 100000,
  createdAt: DateTime(2026, 12),
  fromAsset: 'L-BTC',
  toAsset: 'BTC',
);

void main() {
  test('rescues through the swaps capability', () async {
    final swaps = _Rescue(const Ok(null));

    final result = await RescueRestoredSwapUsecase(swaps)
        .execute(restored: _restored, selectedWalletId: 'w-liquid');

    expect(result, isA<Ok<void, SwapsFailure>>());
    expect(swaps.calls, [('restored-1', 'w-liquid')]);
  });

  test('a refused rescue is returned as is', () async {
    final result = await RescueRestoredSwapUsecase(
      _Rescue(const Err(SwapsStorageFailure())),
    ).execute(restored: _restored, selectedWalletId: 'w-liquid');

    expect((result as Err).failure, isA<SwapsStorageFailure>());
  });
}
