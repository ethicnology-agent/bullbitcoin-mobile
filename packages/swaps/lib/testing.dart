import 'package:drift/native.dart';
import 'package:primitives/primitives.dart';

import 'order_swaps.dart';
import 'src/domain/entities/swap_failure.dart';
import 'src/domain/entities/swap.dart';
import 'src/domain/swap_candidates.dart';
import 'src/domain/swap_store.dart';
import 'src/domain/swaps_view_scope.dart';
import 'src/domain/view_scoped_swap_store.dart';
import 'src/orders/data/order_swaps_database.dart';
import 'src/orders/data/order_swaps_store.dart';

({OrderSwaps orders, Future<void> Function() close}) orderSwapsForTesting() {
  final database = OrderSwapsDatabase(NativeDatabase.memory());
  return (orders: createOrderSwaps(database), close: database.close);
}

/// The view-scoped read that `Swaps.store` publishes, over [stored].
SwapStore viewScopedSwapStoreForTesting(
  SwapStore stored,
  SwapsViewScope views,
) => ViewScopedSwapStore(stored, _ListedCandidates(stored), views);

/// Candidates read from a test store's full list.
final class _ListedCandidates implements SwapCandidates {
  final SwapStore _stored;

  const _ListedCandidates(this._stored);

  @override
  Future<Result<List<Swap>, SwapsFailure>> candidatesById(
    String swapId,
  ) async => (await _stored.all()).map(
    (swaps) => [
      for (final swap in swaps)
        if (swap.id == swapId) swap,
    ],
  );

  @override
  Future<Result<List<Swap>, SwapsFailure>> candidatesByTxId(
    String txId,
  ) async => (await _stored.all()).map(
    (swaps) => [
      for (final swap in swaps)
        if (swap.sendTxId == txId ||
            swap.receiveTxId == txId ||
            swap.refundTxId == txId)
          swap,
    ],
  );

  @override
  Future<Result<Set<(String, String)>, SwapsFailure>>
  storedIdentities() async => (await _stored.all()).map(
    (swaps) => {
      for (final swap in swaps) (swap.network.persistenceCode, swap.id),
    },
  );

  @override
  Stream<void> changes(String swapId) => _stored.watch(swapId).map((_) {});
}

/// An open view for tests. It holds [wallets], or every wallet when null;
/// with a [failure], reading the view fails. Mutable so a test can switch
/// views or drop a wallet between operations.
final class FakeSwapsViewScope implements SwapsViewScope {
  String id;
  Set<String>? wallets;
  SwapsFailure? failure;

  FakeSwapsViewScope({this.id = 'all', this.wallets, this.failure});

  @override
  Future<Result<SwapsView, SwapsFailure>> current() async => switch (failure) {
    final failure? => Err(failure),
    null => Ok(_FakeSwapsView(this, id)),
  };
}

final class _FakeSwapsView implements SwapsView {
  final FakeSwapsViewScope _scope;
  @override
  bool get isCurrent => _scope.id == id && _scope.failure == null;

  @override
  final String id;

  _FakeSwapsView(this._scope, this.id);

  @override
  Future<Result<bool, SwapsFailure>> holdsWallet(String walletId) async =>
      switch (_scope.failure) {
        final failure? => Err(failure),
        null => Ok(_scope.wallets?.contains(walletId) ?? true),
      };
}
