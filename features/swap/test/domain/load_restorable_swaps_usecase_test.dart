import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:swap_feature/src/domain/usecases/load_restorable_swaps_usecase.dart';
import 'package:swaps/swaps.dart';

final class _Restore implements SwapRestore {
  Result<List<RestorableSwap>, SwapsFailure> outcome;
  int calls = 0;

  _Restore(this.outcome);

  @override
  Future<Result<List<RestorableSwap>, SwapsFailure>> restorableSwaps() async {
    calls++;
    return outcome;
  }
}

void main() {
  test('reads the restore list from the swaps capability', () async {
    final restorable = RestorableSwap(
      swap: RestoredSwap(
        id: 'restored-1',
        kind: RestoredSwapKind.crossChain,
        status: SwapStatus.refundable,
        recoverable: true,
        amountSat: 100000,
        createdAt: DateTime(2026, 12),
        fromAsset: 'L-BTC',
        toAsset: 'BTC',
      ),
      existsLocally: false,
    );
    final swaps = _Restore(Ok([restorable]));

    final result = await LoadRestorableSwapsUsecase(swaps).execute();

    expect((result as Ok).value, [restorable]);
    expect(swaps.calls, 1);
  });

  test('a capability failure is returned as is', () async {
    final result = await LoadRestorableSwapsUsecase(
      _Restore(const Err(SwapsStorageFailure())),
    ).execute();

    expect((result as Err).failure, isA<SwapsStorageFailure>());
  });
}
