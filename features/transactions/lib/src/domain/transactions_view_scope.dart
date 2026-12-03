import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';
import 'package:transactions/src/domain/transaction_failure.dart';

/// The wallets the active view holds, as far as the history export needs them.
///
/// `Ok(false)` means the wallet is not in this view and is treated as absent; a
/// storage failure is an `Err`, never an empty or negative answer.
abstract interface class TransactionsViewScope {
  @useResult
  Future<Result<bool, TransactionFailure>> holdsWallet(String walletId);
}
