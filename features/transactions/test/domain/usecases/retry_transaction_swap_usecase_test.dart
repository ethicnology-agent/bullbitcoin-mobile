import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:swaps/swaps.dart';
import 'package:transactions/src/domain/transaction_failure.dart';
import 'package:transactions/src/domain/usecases/retry_transaction_swap_usecase.dart';

void main() {
  final claimable = Swap.lnReceive(
    id: 'swap-1',
    keyIndex: 0,
    type: SwapType.lightningToBitcoin,
    status: SwapStatus.claimable,
    network: BitcoinNetwork.mainnet,
    creationTime: DateTime.utc(2026),
    receiveWalletId: 'wallet-1',
    invoice: 'lnbc1',
  );

  test(
    'passes the supplied swap to the engine and returns its update',
    () async {
      final completed = claimable.copyWith(status: SwapStatus.completed);
      final retry = RetryTransactionSwapUsecase(({required Swap swap}) async {
        expect(swap, same(claimable));
        return Ok(completed);
      });

      expect(
        await retry.execute(claimable),
        isA<Ok<Swap, TransactionFailure>>().having(
          (result) => result.value,
          'updated swap',
          same(completed),
        ),
      );
    },
  );

  test('maps an engine refusal to a transaction retry failure', () async {
    const failure = SwapsNetworkFailure('electrum unreachable');
    final retry = RetryTransactionSwapUsecase(
      ({required Swap swap}) async => const Err(failure),
    );

    expect(
      await retry.execute(claimable),
      isA<Err<Swap, TransactionFailure>>().having(
        (result) => result.failure,
        'failure',
        isA<TransactionSwapRetryFailure>().having(
          (failure) => failure.logMessage,
          'diagnostic',
          failure.logMessage,
        ),
      ),
    );
  });
}
