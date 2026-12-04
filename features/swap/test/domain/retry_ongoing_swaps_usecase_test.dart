import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:swap_feature/src/domain/usecases/retry_ongoing_swaps_usecase.dart';
import 'package:swaps/order_swaps.dart';
import 'package:swaps/swaps.dart';

void main() {
  test(
    'returns a feature failure when foreground refresh cannot read swaps',
    () async {
      const failure = SwapsStorageFailure('view unavailable');
      final retry = RetryOngoingSwapsUsecase(() async => const Err(failure));

      expect(
        await retry.execute(),
        isA<Err<void, SwapFailure>>().having(
          (result) => result.failure,
          'failure',
          isA<SwapUnexpectedFailure>().having(
            (failure) => failure.logMessage,
            'diagnostic',
            failure.logMessage,
          ),
        ),
      );
    },
  );

  test('preserves successful refresh', () async {
    final retry = RetryOngoingSwapsUsecase(() async => const Ok(null));

    expect(await retry.execute(), isA<Ok<void, SwapFailure>>());
  });
}
