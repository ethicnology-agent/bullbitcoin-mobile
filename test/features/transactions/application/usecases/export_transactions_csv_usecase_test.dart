import 'package:swaps/order_swaps.dart';
import 'package:primitives/primitives.dart';
import 'package:swaps/swaps.dart';
import 'package:transactions/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:bull_payjoin/bull_payjoin.dart';

class _MockGetTransactionsUsecase extends Mock
    implements GetTransactionsUsecase {}

/// A view holding [held] (every wallet when null); [broken] fails the read.
final class _FakeViewScope implements TransactionsViewScope, TransactionsView {
  final Set<String>? held;
  final bool broken;
  var _current = true;

  _FakeViewScope({this.held, this.broken = false});

  /// Moves the session to another view.
  void switchView() => _current = false;

  @override
  Future<Result<TransactionsView, TransactionFailure>> current() async =>
      Ok(this);

  @override
  bool get isCurrent => _current;

  @override
  Future<Result<List<String>, TransactionFailure>> walletIds() async => Ok([
    for (final walletId in _wallets)
      if (held?.contains(walletId) ?? true) walletId,
  ]);

  @override
  Future<Result<bool, TransactionFailure>> holdsWallet(String walletId) async {
    if (broken) return const Err(TransactionUnexpectedFailure());
    return Ok(held?.contains(walletId) ?? true);
  }
}

/// Every wallet the fake installation knows.
const _wallets = ['w1', 'w2', 'hidden'];

/// The wallets a row names.
Set<String?> _named(Transaction tx) => {
  tx.walletTransaction?.walletId,
  tx.swap?.walletId,
  if (tx.swap case ChainSwap(:final receiveWalletId)) receiveWalletId,
  tx.orderSwap?.sourceWalletId,
  tx.orderSwap?.destinationWalletId,
  tx.payjoin?.walletId,
}..remove(null);

/// [tx] as the history of [walletId] shows it: a broadcast leg belongs to
/// its own wallet only, so another wallet of the swap sees the swap alone.
Transaction _asSeenBy(Transaction tx, String? walletId) {
  final leg = tx.walletTransaction;
  if (leg == null || leg.walletId == walletId) return tx;
  return Transaction(swap: tx.swap, orderSwap: tx.orderSwap);
}

WalletTransaction _walletTx({
  String walletId = 'w1',
  required String txId,
  required int amountSat,
  Network network = BitcoinNetwork.mainnet,
  WalletTransactionDirection direction = WalletTransactionDirection.incoming,
  int feeSat = 0,
  DateTime? confirmationTime,
}) {
  return WalletTransaction(
    walletId: walletId,
    network: network,
    direction: direction,
    status: WalletTransactionStatus.confirmed,
    txId: txId,
    amountSat: amountSat,
    feeSat: feeSat,
    vsize: 110,
    inputs: const [],
    outputs: const [],
    isRbf: false,
    confirmationTime: confirmationTime,
  );
}

Swap _lnReceive({String id = 'swap_ln_recv', String? receiveTxid}) =>
    Swap.lnReceive(
      id: id,
      keyIndex: 0,
      type: SwapType.lightningToBitcoin,
      status: SwapStatus.completed,
      network: BitcoinNetwork.mainnet,
      creationTime: DateTime.utc(2026, 3, 1, 12),
      receiveWalletId: 'w1',
      invoice: 'lnbc_test_invoice_recv',
      receiveTxid: receiveTxid,
    );

Swap _lnSend({
  String id = 'swap_ln_send',
  String? sendTxid,
  String? preimage,
}) => Swap.lnSend(
  id: id,
  keyIndex: 0,
  type: SwapType.bitcoinToLightning,
  status: SwapStatus.completed,
  network: BitcoinNetwork.mainnet,
  creationTime: DateTime.utc(2026, 3, 2, 14),
  sendWalletId: 'w1',
  invoice: 'lnbc_test_invoice_send',
  paymentAddress: 'bc1qpayaddr',
  paymentAmount: 50000,
  sendTxid: sendTxid,
  preimage: preimage,
);

Swap _chainSwap({
  String id = 'swap_chain',
  String? sendTxid,
  String? receiveTxid,
  String? receiveAddress,
  SwapType type = SwapType.bitcoinToLiquid,
  DateTime? completionTime,
  SwapFees? fees,
}) => Swap.chain(
  id: id,
  keyIndex: 0,
  type: type,
  status: SwapStatus.completed,
  network: BitcoinNetwork.mainnet,
  creationTime: DateTime.utc(2026, 3, 3, 10),
  sendWalletId: 'w1',
  paymentAddress: 'bc1qsendaddr',
  paymentAmount: 100000,
  sendTxid: sendTxid,
  receiveWalletId: 'w2',
  receiveAddress: receiveAddress,
  receiveTxid: receiveTxid,
  completionTime: completionTime,
  fees: fees,
);

void main() {
  late _MockGetTransactionsUsecase getTransactions;
  late ExportTransactionsCsvUsecase usecase;

  ExportTransactionsCsvUsecase inView(_FakeViewScope view) =>
      ExportTransactionsCsvUsecase(
        getTransactionsUsecase: getTransactions,
        formatter: CsvTransactionExportFormatter(),
        views: view,
      );

  setUp(() {
    getTransactions = _MockGetTransactionsUsecase();
    usecase = inView(_FakeViewScope());
  });

  /// Each wallet's history holds the rows that name it.
  void stub(List<Transaction> txs, {void Function()? whileReading}) {
    when(() => getTransactions.execute(walletId: any(named: 'walletId')))
        .thenAnswer((invocation) async {
          whileReading?.call();
          final walletId = invocation.namedArguments[#walletId] as String?;
          return Ok<TransactionHistory, TransactionFailure>(
            TransactionHistory(
              transactions: [
                for (final tx in txs)
                  if (_named(tx).contains(walletId)) _asSeenBy(tx, walletId),
              ],
              exchangeOrders: const ExchangeOrdersMerged(),
            ),
          );
        });
  }

  /// Unwraps the `Result` for the tests that assert on CSV content: there a
  /// failure is a broken test, not a case under test. The failure cases have
  /// their own tests below and switch on the result themselves.
  Future<String> buildCsv({DateTime? start, DateTime? end}) async =>
      switch (await usecase.execute(start: start, end: end)) {
        Ok(:final value) => value,
        Err(:final failure) => fail('expected a CSV, got $failure'),
      };

  test('emits a header and one row per transaction', () async {
    stub([
      Transaction(
        walletTransaction: _walletTx(
          txId: 'abc',
          amountSat: 500000,
          confirmationTime: DateTime.utc(2026, 1, 15, 10, 30),
        ),
      ),
    ]);

    final csv = await buildCsv();
    final lines = csv.trim().split('\n');

    expect(lines.length, 2);
    expect(lines.first, startsWith('date,type,direction,amount_sats'));
    final row = lines[1].split(',');
    expect(row[0], '2026-01-15T10:30:00Z');
    expect(row[1], 'onchain');
    expect(row[2], 'incoming');
    expect(row[3], '500000');
    expect(row[4], '0.00500000');
    expect(row[7], 'abc');
    expect(row[8], 'bitcoin');
  });

  test('marks liquid transactions with the liquid network and type', () async {
    stub([
      Transaction(
        walletTransaction: _walletTx(
          txId: 'lq',
          amountSat: 200000,
          network: LiquidNetwork.mainnet,
          direction: WalletTransactionDirection.outgoing,
          feeSat: 350,
          confirmationTime: DateTime.utc(2026, 2, 1, 8),
        ),
      ),
    ]);

    final row = (await buildCsv()).trim().split('\n')[1].split(',');
    expect(row[1], 'liquid');
    expect(row[2], 'outgoing');
    expect(row[5], '350');
    expect(row[8], 'liquid');
  });

  test('filters by inclusive date range, end rounds to end of day', () async {
    stub([
      Transaction(
        walletTransaction: _walletTx(
          txId: 'before',
          amountSat: 1,
          confirmationTime: DateTime.utc(2025, 12, 31, 23, 59),
        ),
      ),
      Transaction(
        walletTransaction: _walletTx(
          txId: 'inside',
          amountSat: 2,
          confirmationTime: DateTime.utc(2026, 1, 15, 18),
        ),
      ),
      Transaction(
        walletTransaction: _walletTx(
          txId: 'future',
          amountSat: 3,
          confirmationTime: DateTime.utc(2026, 1, 16, 0, 1),
        ),
      ),
    ]);

    final csv = await buildCsv(
      start: DateTime.utc(2026, 1, 1),
      end: DateTime.utc(2026, 1, 15),
    );

    expect(csv, contains('inside'));
    expect(csv, isNot(contains('before')));
    expect(csv, isNot(contains('future')));
  });

  test('null-timestamp tx is excluded when a date range is set', () async {
    stub([
      Transaction(
        walletTransaction: _walletTx(
          txId: 'has_time',
          amountSat: 1000,
          confirmationTime: DateTime.utc(2026, 1, 10),
        ),
      ),
      Transaction(
        walletTransaction: _walletTx(
          txId: 'no_time',
          amountSat: 2000,
          confirmationTime: null,
        ),
      ),
    ]);

    final csv = await buildCsv(
      start: DateTime.utc(2026, 1, 1),
      end: DateTime.utc(2026, 1, 31),
    );

    expect(csv, contains('has_time'));
    expect(csv, isNot(contains('no_time')));
  });

  test(
    'swap status takes precedence over confirmed wallet tx status',
    () async {
      final swap = _lnReceive(receiveTxid: 'recv_txid');
      stub([
        Transaction(
          swap: swap.copyWith(status: SwapStatus.claimable),
          walletTransaction: _walletTx(
            txId: 'recv_txid',
            amountSat: 80000,
            confirmationTime: DateTime.utc(2026, 3, 1, 12),
          ),
        ),
      ]);

      final row = (await buildCsv()).trim().split('\n')[1].split(',');
      expect(row[6], 'pending');
    },
  );

  test('fails with an empty-export failure when the list is empty', () async {
    stub([]);
    expect(
      await usecase.execute(),
      isA<Err<String, TransactionFailure>>().having(
        (err) => err.failure,
        'failure',
        isA<TransactionExportEmptyFailure>(),
      ),
    );
  });

  test('fails with a range failure when start is after end', () async {
    stub([]);
    expect(
      await usecase.execute(
        start: DateTime.utc(2026, 2, 1),
        end: DateTime.utc(2026, 1, 1),
      ),
      isA<Err<String, TransactionFailure>>().having(
        (err) => err.failure,
        'failure',
        isA<TransactionExportInvalidRangeFailure>(),
      ),
    );
  });

  test('sorts newest-first', () async {
    stub([
      Transaction(
        walletTransaction: _walletTx(
          txId: 'old',
          amountSat: 1,
          confirmationTime: DateTime.utc(2026, 1, 1),
        ),
      ),
      Transaction(
        walletTransaction: _walletTx(
          txId: 'new',
          amountSat: 2,
          confirmationTime: DateTime.utc(2026, 6, 1),
        ),
      ),
    ]);

    final lines = (await buildCsv()).trim().split('\n');
    expect(lines[1], contains('new'));
    expect(lines[2], contains('old'));
  });

  test(
    'LN receive swap row has empty network and address, correct type',
    () async {
      final swap = _lnReceive(receiveTxid: 'recv_txid');
      stub([
        Transaction(
          swap: swap,
          walletTransaction: _walletTx(
            txId: 'recv_txid',
            amountSat: 80000,
            confirmationTime: DateTime.utc(2026, 3, 1, 12),
          ),
        ),
      ]);

      final row = (await buildCsv()).trim().split('\n')[1].split(',');
      expect(row[1], 'lightning_receive');
      expect(row[2], 'incoming');
      expect(row[8], 'lightning'); // network
      expect(row[9], ''); // address
      expect(row[10], 'swap_ln_recv'); // swap_id
      expect(row[11], ''); // preimage (none for receive)
    },
  );

  test('LN send swap row has preimage, empty network and address', () async {
    final swap = _lnSend(sendTxid: 'send_txid', preimage: 'abc123preimage');
    stub([
      Transaction(
        swap: swap,
        walletTransaction: _walletTx(
          txId: 'send_txid',
          amountSat: 50000,
          direction: WalletTransactionDirection.outgoing,
          feeSat: 120,
          confirmationTime: DateTime.utc(2026, 3, 2, 14),
        ),
      ),
    ]);

    final row = (await buildCsv()).trim().split('\n')[1].split(',');
    expect(row[1], 'lightning_send');
    expect(row[2], 'outgoing');
    expect(row[8], 'lightning'); // network
    expect(row[9], ''); // address
    expect(row[10], 'swap_ln_send'); // swap_id
    expect(row[11], 'abc123preimage'); // preimage
  });

  test(
    'chain swap: both legs exported with direction-specific network',
    () async {
      final swap = _chainSwap(
        sendTxid: 'chain_send_txid',
        receiveTxid: 'chain_recv_txid',
        receiveAddress: 'VJLCbLBTCksDqx1',
        type: SwapType.bitcoinToLiquid,
        completionTime: DateTime.utc(2026, 3, 3, 12),
        fees: const SwapFees(lockupFee: 500, claimFee: 200),
      );
      stub([
        Transaction(
          swap: swap,
          walletTransaction: _walletTx(
            txId: 'chain_send_txid',
            amountSat: 100000,
            direction: WalletTransactionDirection.outgoing,
            confirmationTime: DateTime.utc(2026, 3, 3, 10),
          ),
        ),
        Transaction(
          swap: swap,
          walletTransaction: _walletTx(
            txId: 'chain_recv_txid',
            amountSat: 99000,
            network: LiquidNetwork.mainnet,
            direction: WalletTransactionDirection.incoming,
            confirmationTime: DateTime.utc(2026, 3, 3, 11),
          ),
        ),
      ]);

      final lines = (await buildCsv()).trim().split('\n');
      expect(lines.length, 3, reason: 'both legs are exported');

      final rowsByTxid = {
        for (final line in lines.skip(1)) line.split(',')[7]: line.split(','),
      };
      final sendRow = rowsByTxid['chain_send_txid']!;
      final receiveRow = rowsByTxid['chain_recv_txid']!;

      expect(sendRow[1], 'chain_swap');
      expect(sendRow[2], 'outgoing');
      expect(sendRow[5], '500'); // fee_sats = lockup fee
      expect(sendRow[8], 'bitcoin'); // network = send network for outgoing leg
      expect(
        sendRow[0],
        '2026-03-03T10:00:00Z',
      ); // date = outgoing leg's block time
      expect(sendRow[13], 'bitcoin'); // send_network
      expect(sendRow[14], 'liquid'); // receive_network

      expect(receiveRow[1], 'chain_swap');
      expect(receiveRow[2], 'incoming');
      expect(receiveRow[5], '200'); // fee_sats = claim fee
      expect(
        receiveRow[8],
        'liquid',
      ); // network = receive network for incoming leg
      expect(
        receiveRow[0],
        '2026-03-03T11:00:00Z',
      ); // date = incoming leg's block time
      expect(receiveRow[9], 'VJLCbLBTCksDqx1'); // address = receiveAddress
      expect(receiveRow[13], 'bitcoin');
      expect(receiveRow[14], 'liquid');
    },
  );

  test(
    'incoming leg without confirmationTime falls back to swap.completionTime',
    () async {
      final swap = _chainSwap(
        sendTxid: 'chain_send_a',
        receiveTxid: 'chain_recv_a',
        type: SwapType.bitcoinToLiquid,
        completionTime: DateTime.utc(2026, 4, 1, 9, 30),
      );
      stub([
        Transaction(
          swap: swap,
          walletTransaction: _walletTx(
            txId: 'chain_send_a',
            amountSat: 100000,
            direction: WalletTransactionDirection.outgoing,
            confirmationTime: DateTime.utc(2026, 4, 1, 8),
          ),
        ),
        Transaction(
          swap: swap,
          walletTransaction: _walletTx(
            txId: 'chain_recv_a',
            amountSat: 99000,
            network: LiquidNetwork.mainnet,
            direction: WalletTransactionDirection.incoming,
            confirmationTime: null, // claim tx not yet seen confirmed
          ),
        ),
      ]);

      final lines = (await buildCsv()).trim().split('\n');
      final rowsByTxid = {
        for (final line in lines.skip(1)) line.split(',')[7]: line.split(','),
      };
      // outgoing leg: its own block time
      expect(rowsByTxid['chain_send_a']![0], '2026-04-01T08:00:00Z');
      // incoming leg: falls back to swap.completionTime
      expect(rowsByTxid['chain_recv_a']![0], '2026-04-01T09:30:00Z');
    },
  );

  test('incoming leg with neither confirmationTime nor completionTime falls back to outgoing leg time', () async {
    final swap = _chainSwap(
      sendTxid: 'chain_send_b',
      receiveTxid: 'chain_recv_b',
      type: SwapType.bitcoinToLiquid,
    );
    stub([
      Transaction(
        swap: swap,
        walletTransaction: _walletTx(
          txId: 'chain_send_b',
          amountSat: 100000,
          direction: WalletTransactionDirection.outgoing,
          confirmationTime: DateTime.utc(2026, 4, 2, 8),
        ),
      ),
      Transaction(
        swap: swap,
        walletTransaction: _walletTx(
          txId: 'chain_recv_b',
          amountSat: 99000,
          network: LiquidNetwork.mainnet,
          direction: WalletTransactionDirection.incoming,
          confirmationTime: null,
        ),
      ),
    ]);

    final lines = (await buildCsv()).trim().split('\n');
    final rowsByTxid = {
      for (final line in lines.skip(1)) line.split(',')[7]: line.split(','),
    };
    expect(rowsByTxid['chain_send_b']![0], '2026-04-02T08:00:00Z');
    // incoming leg has no own confirmation and no completion → outgoing leg's time
    expect(rowsByTxid['chain_recv_b']![0], '2026-04-02T08:00:00Z');
  });

  test('chain swap with only send leg (no receive yet) is kept', () async {
    final swap = _chainSwap(sendTxid: 'chain_send_only', receiveTxid: null);
    stub([
      Transaction(
        swap: swap,
        walletTransaction: _walletTx(
          txId: 'chain_send_only',
          amountSat: 100000,
          direction: WalletTransactionDirection.outgoing,
          confirmationTime: DateTime.utc(2026, 3, 3, 10),
        ),
      ),
    ]);

    final lines = (await buildCsv()).trim().split('\n');
    expect(lines.length, 2);
    final row = lines[1].split(',');
    expect(row, contains('chain_send_only'));
    expect(row[8], 'bitcoin'); // network = send network (the kept leg)
  });

  test('a chain swap between two held wallets keeps its unbroadcast side '
      'out of the file', () async {
    final swap = _chainSwap(sendTxid: 'chain_send_only', receiveTxid: null);
    stub([
      Transaction(
        swap: swap,
        walletTransaction: _walletTx(
          txId: 'chain_send_only',
          amountSat: 100000,
          direction: WalletTransactionDirection.outgoing,
          confirmationTime: DateTime.utc(2026, 3, 3, 10),
        ),
      ),
    ]);

    final csv = await inView(_FakeViewScope(held: {'w1', 'w2'})).execute();

    final lines = (csv as Ok<String, TransactionFailure>).value.trim().split(
      '\n',
    );
    expect(lines.length, 2, reason: 'one row for the one broadcast leg');
  });

  test('expired swaps are excluded from the export', () async {
    stub([
      Transaction(
        swap: _lnSend(
          id: 'expired_swap',
          sendTxid: 'expired_tx',
        ).copyWith(status: SwapStatus.expired),
        walletTransaction: _walletTx(
          txId: 'expired_tx',
          amountSat: 50000,
          direction: WalletTransactionDirection.outgoing,
          confirmationTime: DateTime.utc(2026, 3, 2, 14),
        ),
      ),
      Transaction(
        walletTransaction: _walletTx(
          txId: 'non_swap_tx',
          amountSat: 30000,
          confirmationTime: DateTime.utc(2026, 3, 4, 10),
        ),
      ),
    ]);

    final csv = await buildCsv();
    expect(csv, isNot(contains('expired_swap')));
    expect(csv, isNot(contains('expired_tx')));
    expect(csv, contains('non_swap_tx'));
  });

  test('payjoin send row has correct type and bitcoin network', () async {
    final payjoin = PayjoinSenderSession(
      status: PayjoinStatus.requested,
      uri: 'pj://test',
      network: BitcoinNetwork.mainnet,
      walletId: 'w1',
      originalTransactionId: 'pj_orig_txid',
      amount: Sats.fromInt(75000),
      createdAt: DateTime.utc(2026, 4, 1, 9),
      expiresAt: DateTime.utc(2026, 4, 1, 10),
    );
    stub([Transaction(payjoin: payjoin)]);

    final row = (await buildCsv()).trim().split('\n')[1].split(',');
    expect(row[1], 'payjoin_send');
    expect(row[2], 'outgoing');
    expect(row[8], 'bitcoin');
  });

  test('payjoin receive row has correct type', () async {
    final payjoin = PayjoinReceiverSession(
      status: PayjoinStatus.started,
      id: 'pj_recv_id',
      network: BitcoinNetwork.mainnet,
      walletId: 'w1',
      payjoinUri: 'pj://recv',
      createdAt: DateTime.utc(2026, 4, 2, 11),
      expiresAt: DateTime.utc(2026, 4, 2, 12),
      amount: Sats.fromInt(60000),
    );
    stub([Transaction(payjoin: payjoin)]);

    final row = (await buildCsv()).trim().split('\n')[1].split(',');
    expect(row[1], 'payjoin_receive');
    expect(row[2], 'incoming');
    expect(row[8], 'bitcoin');
  });

  group('in a view', () {
    final at = DateTime.utc(2026, 1, 15, 10, 30);

    test('exports only transactions of wallets the view holds', () async {
      stub([
        Transaction(
          walletTransaction: _walletTx(
            txId: 'held',
            amountSat: 1000,
            confirmationTime: at,
          ),
        ),
        Transaction(
          walletTransaction: _walletTx(
            walletId: 'hidden',
            txId: 'other',
            amountSat: 2000,
            confirmationTime: at,
          ),
        ),
      ]);

      final result = await inView(_FakeViewScope(held: {'w1'})).execute();

      final csv = (result as Ok<String, TransactionFailure>).value;
      expect(csv, contains('held'));
      expect(csv, isNot(contains('other')));
    });

    test('a chain swap leaves only when the view holds both sides', () async {
      stub([
        Transaction(
          swap: _chainSwap(sendTxid: 'send', receiveTxid: 'recv'),
        ),
      ]);

      final result = await inView(_FakeViewScope(held: {'w1'})).execute();

      switch (result) {
        case Ok():
          fail('the receive side belongs to a wallet outside the view');
        case Err(:final failure):
          expect(failure, isA<TransactionExportEmptyFailure>());
      }
    });

    test('nothing held reads as an empty history', () async {
      stub([
        Transaction(
          walletTransaction: _walletTx(
            walletId: 'hidden',
            txId: 'other',
            amountSat: 2000,
            confirmationTime: at,
          ),
        ),
      ]);

      final result = await inView(_FakeViewScope(held: {})).execute();

      expect(
        (result as Err<String, TransactionFailure>).failure,
        isA<TransactionExportEmptyFailure>(),
      );
    });

    test('an unreadable view fails instead of exporting less', () async {
      stub([
        Transaction(
          walletTransaction: _walletTx(
            txId: 'held',
            amountSat: 1000,
            confirmationTime: at,
          ),
        ),
      ]);

      final result = await inView(_FakeViewScope(broken: true)).execute();

      expect(
        (result as Err<String, TransactionFailure>).failure,
        isA<TransactionUnexpectedFailure>(),
      );
    });

    Transaction orderSwap({String? source, String? destination}) => Transaction(
      orderSwap: OrderSwapRecord(
        localId: 'local-1',
        purpose: OrderSwapPurpose.transfer,
        network: LiquidNetwork.mainnet,
        inNetwork: OrderSwapNetwork.liquid,
        outNetwork: OrderSwapNetwork.bitcoin,
        isInAmountFixed: false,
        requestedAmountSat: BigInt.from(1000),
        sourceWalletId: source,
        destinationWalletId: destination,
        destination: 'bc1destination',
        fallback: 'lq1fallback',
        createdAt: at,
        localStatus: OrderSwapLocalStatus.creating,
      ),
    );

    Future<Result<String, TransactionFailure>> exportOrderSwap({
      String? source,
      String? destination,
    }) {
      stub([orderSwap(source: source, destination: destination)]);
      return inView(_FakeViewScope(held: {'w1', 'w2'})).execute();
    }

    test('a row naming no wallet is never exported', () async {
      final result = await exportOrderSwap();

      expect(
        (result as Err<String, TransactionFailure>).failure,
        isA<TransactionExportEmptyFailure>(),
      );
    });

    test('an order swap between held wallets is exported', () async {
      for (final (source, destination) in [
        ('w1', 'w2'),
        ('w1', null),
        (null, 'w2'),
      ]) {
        final result = await exportOrderSwap(
          source: source,
          destination: destination,
        );

        expect(
          result,
          isA<Ok<String, TransactionFailure>>(),
          reason: '$source -> $destination',
        );
      }
    });

    test('an order swap between two held wallets with one broadcast leg is '
        'one row', () async {
      final record = orderSwap(source: 'w1', destination: 'w2').orderSwap;
      stub([
        Transaction(
          orderSwap: record,
          walletTransaction: _walletTx(
            walletId: 'w2',
            txId: 'order_payout',
            amountSat: 1000,
            direction: WalletTransactionDirection.incoming,
            confirmationTime: at,
          ),
        ),
      ]);

      final result = await inView(_FakeViewScope(held: {'w1', 'w2'})).execute();

      final rows = (result as Ok<String, TransactionFailure>).value
          .trim()
          .split('\n')
          .skip(1)
          .toList();
      expect(rows, hasLength(1));
      expect(rows.single.split(',')[7], 'order_payout');
    });

    test('an order swap touching a hidden wallet is not exported', () async {
      for (final (source, destination) in [
        ('hidden', null),
        (null, 'hidden'),
        ('w1', 'hidden'),
        ('hidden', 'w2'),
      ]) {
        final result = await exportOrderSwap(
          source: source,
          destination: destination,
        );

        expect(
          (result as Err<String, TransactionFailure>).failure,
          isA<TransactionExportEmptyFailure>(),
          reason: '$source -> $destination',
        );
      }
    });

    test('a view switch before delivery refuses the file', () async {
      final view = _FakeViewScope();
      stub([
        Transaction(
          walletTransaction: _walletTx(
            txId: 'held',
            amountSat: 1000,
            confirmationTime: at,
          ),
        ),
      ], whileReading: view.switchView);

      final result = await inView(view).execute();

      expect(
        (result as Err<String, TransactionFailure>).failure,
        isA<TransactionExportFailure>(),
      );
    });

    test('a hidden wallet whose history fails is never read', () async {
      stub([
        Transaction(
          walletTransaction: _walletTx(
            txId: 'held',
            amountSat: 1000,
            confirmationTime: at,
          ),
        ),
      ]);
      when(() => getTransactions.execute(walletId: 'hidden')).thenAnswer(
        (_) async => const Err(TransactionAggregationFailure('unreadable')),
      );

      final result = await inView(_FakeViewScope(held: {'w1'})).execute();

      expect(
        (result as Ok<String, TransactionFailure>).value,
        contains('held'),
      );
      verifyNever(() => getTransactions.execute(walletId: 'hidden'));
    });
  });
}
