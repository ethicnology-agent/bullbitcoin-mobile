import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';
import 'package:transactions/src/domain/transaction_failure.dart';

/// The wallet view open in the foreground session, as the history export
/// needs it.
abstract interface class TransactionsViewScope {
  /// The view open now, captured for one operation. Fails when no view is
  /// open or the session cannot be read.
  @useResult
  Future<Result<TransactionsView, TransactionFailure>> current();
}

/// One open view, valid until the session is locked or switched.
abstract interface class TransactionsView {
  /// Whether this view is still the one open. A lock or a switch makes it
  /// false for good; a result built under it is then refused.
  bool get isCurrent;

  /// The ids of every wallet the view holds, on every network.
  @useResult
  Future<Result<List<String>, TransactionFailure>> walletIds();

  /// Whether the view holds [walletId]. `false` hides the wallet's data as
  /// absent; an [Err] is a storage failure, never an answer.
  @useResult
  Future<Result<bool, TransactionFailure>> holdsWallet(String walletId);
}
