import 'package:primitives/primitives.dart';
import 'package:transactions/src/domain/transaction_failure.dart';
import 'package:transactions/src/domain/transactions_view_scope.dart';

// TODO(mirage): wire to the secrets ActiveViewScope in slice 2/3 integration.
/// Holds every wallet, so the export behaves as before views existed.
final class WholeInstallationTransactionsViewScope
    implements TransactionsViewScope {
  const WholeInstallationTransactionsViewScope();

  @override
  Future<Result<bool, TransactionFailure>> holdsWallet(String walletId) async =>
      const Ok(true);
}
