import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart';

import '../domain/transaction_failure.dart';
import '../domain/transactions_view_scope.dart';

final class SecretsTransactionsViewScope implements TransactionsViewScope {
  final ActiveView? Function() _capture;
  const SecretsTransactionsViewScope(this._capture);

  @override
  Future<Result<TransactionsView, TransactionFailure>> current() async {
    final view = _capture();
    return view == null ? const Err(_unavailable) : Ok(_TransactionsView(view));
  }
}

const _unavailable = TransactionAggregationFailure('Wallet view unavailable');

final class _TransactionsView implements TransactionsView {
  final ActiveView _view;
  const _TransactionsView(this._view);

  @override
  bool get isCurrent => _view.isCurrent;

  @override
  Future<Result<List<String>, TransactionFailure>> walletIds() async =>
      (await _view.walletIds()).mapErr((_) => _unavailable);

  @override
  Future<Result<bool, TransactionFailure>> holdsWallet(String walletId) async =>
      (await _view.holdsWallet(walletId)).mapErr((_) => _unavailable);
}
