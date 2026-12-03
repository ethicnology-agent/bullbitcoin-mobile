import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart'
    show UnreadableWalletFailure, WalletInventory;
import 'package:transactions/src/domain/transaction_failure.dart';
import 'package:transactions/src/domain/transactions_view_scope.dart';

// TODO(mirage): wire to the secrets ActiveViewScope in slice 2/3 integration.
/// One view holding every wallet of [_inventory], so the export behaves as
/// before views existed.
final class WholeInstallationTransactionsViewScope
    implements TransactionsViewScope, TransactionsView {
  final WalletInventory _inventory;

  const WholeInstallationTransactionsViewScope(this._inventory);

  @override
  Future<Result<TransactionsView, TransactionFailure>> current() async =>
      Ok(this);

  @override
  bool get isCurrent => true;

  @override
  Future<Result<List<String>, TransactionFailure>> walletIds() async {
    final ids = <String>[];
    for (final network in <Network>[
      ...BitcoinNetwork.values,
      ...LiquidNetwork.values,
    ]) {
      if (network.env == NetworkEnv.signet) continue;
      switch (await _inventory.walletsForNetwork(network)) {
        case Ok(:final value):
          ids.addAll(value.wallets.map((wallet) => wallet.id));
        case Err(failure: UnreadableWalletFailure()):
          // As the history itself does: an unreadable selection is skipped.
          continue;
        case Err(:final failure):
          return Err(
            TransactionAggregationFailure(
              'Wallet inventory: ${failure.runtimeType}',
            ),
          );
      }
    }
    return Ok(ids);
  }

  @override
  Future<Result<bool, TransactionFailure>> holdsWallet(String walletId) async =>
      const Ok(true);
}
