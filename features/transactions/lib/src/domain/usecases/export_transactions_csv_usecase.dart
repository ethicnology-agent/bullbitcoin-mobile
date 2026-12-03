import 'package:swaps/swaps.dart';
import 'package:transactions/src/domain/transaction_export_formatter.dart';
import 'package:transactions/src/domain/entities/transaction.dart';
import 'package:primitives/primitives.dart';
import 'package:transactions/src/domain/transaction_failure.dart';
import 'package:transactions/src/domain/transactions_view_scope.dart';
import 'package:bull_logger/bull_logger.dart';
import 'package:meta/meta.dart';
import 'package:transactions/src/domain/usecases/get_transactions_usecase.dart';

// this covers self-custodial wallet activity only, not exchange orders
class ExportTransactionsCsvUsecase {
  final GetTransactionsUsecase _getTransactionsUsecase;
  final TransactionExportFormatter _formatter;
  final TransactionsViewScope _views;

  ExportTransactionsCsvUsecase({
    required this._getTransactionsUsecase,
    required this._formatter,
    required this._views,
  });

  @useResult
  Future<Result<String, TransactionFailure>> execute({
    DateTime? start,
    DateTime? end,
  }) async {
    if (start != null && end != null && start.isAfter(end)) {
      return const Err(TransactionExportInvalidRangeFailure());
    }

    // One view captured before anything is read: a lock or a view switch
    // before the file is delivered refuses the export.
    final TransactionsView view;
    switch (await _views.current()) {
      case Ok(:final value):
        view = value;
      case Err(:final failure):
        return Err(failure);
    }

    // Only the view's own wallets are read, so a wallet outside it can
    // neither add rows nor fail the export.
    final List<String> walletIds;
    switch (await view.walletIds()) {
      case Ok(:final value):
        walletIds = value;
      case Err(:final failure):
        return Err(failure);
    }
    final read = <Transaction>{};
    for (final walletId in walletIds) {
      switch (await _getTransactionsUsecase.execute(walletId: walletId)) {
        case Ok(:final value):
          read.addAll(value.transactions);
        case Err(:final failure):
          return Err(failure);
      }
    }
    final transactions = _withoutSwapOnlyDuplicates(read);

    // Preserve the input's UTC-ness when rounding up to the next day:
    // building a plain (local) DateTime from a UTC end's wall-clock fields
    // shifted the inclusive-day boundary by the machine's UTC offset, so
    // the same export included or excluded edge transactions depending on
    // the device's timezone.
    final exclusiveEnd = end == null
        ? null
        : end.isUtc
        ? DateTime.utc(end.year, end.month, end.day + 1)
        : DateTime(end.year, end.month, end.day + 1);

    final filtered = transactions.where((tx) {
      if (tx.isOrder) return false;
      if (tx.swap?.status == SwapStatus.expired) return false;
      final timestamp = tx.timestamp;
      if (timestamp == null) return start == null && exclusiveEnd == null;
      if (start != null && timestamp.isBefore(start)) return false;
      if (exclusiveEnd != null && !timestamp.isBefore(exclusiveEnd)) {
        return false;
      }
      return true;
    }).toList();

    final rows = <Transaction>[];
    final held = <String, bool>{};
    for (final tx in filtered) {
      final wallets = _walletsOf(tx);
      // A row naming no wallet has no owner to authorize it.
      var visible = wallets.isNotEmpty;
      for (final walletId in wallets) {
        var holds = held[walletId];
        if (holds == null) {
          switch (await view.holdsWallet(walletId)) {
            case Ok(:final value):
              holds = held[walletId] = value;
            case Err(:final failure):
              // An unreadable view is a visible failure, never a smaller file.
              return Err(failure);
          }
        }
        if (!holds) {
          visible = false;
          break;
        }
      }
      if (visible) rows.add(tx);
    }
    rows.sort(_byTimestamp);
    // Formatting is synchronous: nothing after this check runs in another
    // view.
    if (!view.isCurrent) {
      return const Err(TransactionExportFailure('view changed'));
    }

    if (rows.isEmpty) {
      return const Err(TransactionExportEmptyFailure());
    }

    try {
      return Ok(_formatter.format(rows));
    } catch (e, st) {
      log.severe(
        message: 'Failed to format the CSV export',
        error: e.runtimeType,
        trace: st,
      );
      return Err(TransactionExportFailure('format failed: ${e.runtimeType}'));
    }
  }

  /// A swap between two held wallets is read through both. The wallet whose
  /// leg is not broadcast yet sees it as a swap-only row; once a broadcast
  /// leg of the same swap is present, that row would be a duplicate. Two
  /// broadcast legs stay two rows.
  List<Transaction> _withoutSwapOnlyDuplicates(Set<Transaction> read) {
    String? swapKey(Transaction tx) => switch (tx) {
      Transaction(swap: final swap?) => 'swap:${swap.id}',
      Transaction(orderSwap: final record?) => 'order:${record.localId}',
      _ => null,
    };
    final broadcast = {
      for (final tx in read)
        if (tx.walletTransaction != null) ?swapKey(tx),
    };
    return [
      for (final tx in read)
        if (tx.walletTransaction != null || !broadcast.contains(swapKey(tx)))
          tx,
    ];
  }

  /// Every wallet a row describes: a row leaves the device only when the
  /// active view holds all of them. An absent optional side (an external
  /// receive address) names no wallet.
  Set<String> _walletsOf(Transaction tx) => {
    ?tx.walletTransaction?.walletId,
    ...switch (tx.swap) {
      LnReceiveSwap(:final receiveWalletId) => [receiveWalletId],
      LnSendSwap(:final sendWalletId) => [sendWalletId],
      ChainSwap(:final sendWalletId, :final receiveWalletId) => [
        sendWalletId,
        ?receiveWalletId,
      ],
      null => const <String>[],
    },
    ?tx.orderSwap?.sourceWalletId,
    ?tx.orderSwap?.destinationWalletId,
    ?tx.payjoin?.walletId,
  };

  int _byTimestamp(Transaction a, Transaction b) {
    final at = a.timestamp;
    final bt = b.timestamp;
    if (at == null && bt == null) return 0;
    if (at == null) return -1;
    if (bt == null) return 1;
    return bt.compareTo(at);
  }
}
