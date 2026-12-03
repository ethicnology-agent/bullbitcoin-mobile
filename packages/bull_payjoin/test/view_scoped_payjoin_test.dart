import 'dart:async';

import 'package:bull_payjoin/bull_payjoin.dart';
import 'package:bull_payjoin/testing.dart';
import 'package:primitives/primitives.dart';
import 'package:test/test.dart';

const _visibleWallet = 'visible-wallet';
const _hiddenWallet = 'hidden-wallet';
const _txid = 'aa';

final _createdAt = DateTime.utc(2026, 12, 3);

PayjoinReceiverSession _receiver(String id, String walletId) =>
    PayjoinReceiverSession(
      status: PayjoinStatus.requested,
      id: id,
      network: BitcoinNetwork.testnet,
      walletId: walletId,
      createdAt: _createdAt,
      expiresAt: _createdAt.add(const Duration(hours: 1)),
      payjoinUri: 'bitcoin:tb1q?pj=$id',
      originalTransactionId: _txid,
    );

PayjoinSenderSession _sender(String uri, String walletId) =>
    PayjoinSenderSession(
      status: PayjoinStatus.requested,
      uri: uri,
      network: BitcoinNetwork.testnet,
      walletId: walletId,
      createdAt: _createdAt,
      expiresAt: _createdAt.add(const Duration(hours: 1)),
      amount: Sats(BigInt.from(1000)),
      originalTransactionId: _txid,
    );

/// Every session of the installation, with a record of the commands that
/// reached it.
final class _Installation implements PayjoinSender, PayjoinSessions {
  final Map<String, PayjoinSession> sessions;
  final calls = <String>[];
  final updates =
      StreamController<Result<PayjoinSession, PayjoinFailure>>.broadcast();

  _Installation(Iterable<PayjoinSession> values)
    : sessions = {for (final value in values) value.id: value};

  Payjoin get payjoin => Payjoin(
    sender: this,
    receiver: _ReceiverStart(this),
    sessions: this,
    policy: Payjoin.unavailable(const PayjoinUnavailableFailure()).policy,
    diagnostics: Payjoin.unavailable(const PayjoinUnavailableFailure())
        .diagnostics,
  );

  @override
  Future<Result<PayjoinSession?, PayjoinFailure>> byId(String id) async =>
      Ok(sessions[id]);

  @override
  Future<Result<List<PayjoinSession>, PayjoinFailure>> byTransactionId(
    String transactionId,
  ) async => Ok([
    for (final value in sessions.values)
      if (value.originalTransactionId == transactionId) value,
  ]);

  @override
  Future<Result<List<PayjoinSession>, PayjoinFailure>> list(
    PayjoinSessionFilter filter,
  ) async {
    calls.add('list');
    return Ok([
      for (final value in sessions.values)
        if (filter.walletId == null || filter.walletId == value.walletId) value,
    ]);
  }

  @override
  Stream<Result<PayjoinSession, PayjoinFailure>> watch({
    Set<String>? sessionIds,
    BitcoinNetwork? network,
  }) => updates.stream;

  @override
  Future<Result<Set<Outpoint>, PayjoinFailure>> reservedOutpoints({
    required BitcoinNetwork network,
  }) async =>
      Ok({for (final value in sessions.values) (txId: value.id, vout: 0)});

  @override
  Future<Result<List<PayjoinInputReservation>, PayjoinFailure>>
  inputReservations() async => Ok([
    for (final value in sessions.values)
      PayjoinInputReservation(
        outpoint: (txId: value.id, vout: 0),
        sessionId: value.id,
        role: PayjoinParty.recipient,
        walletId: value.walletId,
        network: value.network,
        status: value.status,
      ),
  ]);

  @override
  Future<Result<String?, PayjoinFailure>> visibleTransaction(String id) async {
    calls.add('visibleTransaction $id');
    return const Ok(_txid);
  }

  @override
  Future<Result<PayjoinSenderSession, PayjoinFailure>> start(
    StartPayjoinSender request,
  ) async {
    calls.add('start sender ${request.walletId}');
    return Ok(_sender(request.bip21Uri, request.walletId));
  }

  @override
  Future<Result<PayjoinSession, PayjoinFailure>> broadcastOriginal(
    String id,
  ) async {
    calls.add('broadcast $id');
    return Ok(sessions[id] ?? _receiver(id, _visibleWallet));
  }

  @override
  Future<Result<PayjoinSession, PayjoinFailure>> retryProposal(
    String id,
  ) async {
    calls.add('retry $id');
    return Ok(sessions[id] ?? _receiver(id, _visibleWallet));
  }

  @override
  Future<Result<bool, PayjoinFailure>> canBroadcastOriginal(String id) async {
    calls.add('canBroadcast $id');
    return const Ok(true);
  }

  Future<Result<void, PayjoinFailure>> cancel(String id) async {
    calls.add('cancel $id');
    return const Ok(null);
  }

  Future<Result<void, PayjoinFailure>> disableAll() async {
    calls.add('disableAll');
    return const Ok(null);
  }
}

/// The receiver role over [_Installation], whose `start` is the sender's.
final class _ReceiverStart implements PayjoinReceiver {
  final _Installation _installation;

  _ReceiverStart(this._installation);

  @override
  Future<Result<PayjoinReceiverSession, PayjoinFailure>> start(
    StartPayjoinReceiver request,
  ) async {
    _installation.calls.add('start receiver ${request.walletId}');
    return Ok(_receiver('new', request.walletId));
  }

  @override
  Future<Result<void, PayjoinFailure>> cancel(String id) =>
      _installation.cancel(id);

  @override
  Future<Result<void, PayjoinFailure>> disableAll() =>
      _installation.disableAll();
}

void main() {
  late _Installation installation;
  late FakePayjoinViewScope view;
  late Payjoin scoped;

  final visibleReceiver = _receiver('visiblerecv00001', _visibleWallet);
  final hiddenReceiver = _receiver('hiddenrecv000001', _hiddenWallet);
  final visibleSender = _sender('bitcoin:visible?pj=x', _visibleWallet);
  final hiddenSender = _sender('bitcoin:hidden?pj=x', _hiddenWallet);

  setUp(() {
    installation = _Installation([
      visibleReceiver,
      hiddenReceiver,
      visibleSender,
      hiddenSender,
    ]);
    view = FakePayjoinViewScope([_visibleWallet]);
    scoped = installation.payjoin.scopedTo(view);
  });

  tearDown(() => installation.updates.close());

  group('byId', () {
    test('finds the sender and receiver of a held wallet', () async {
      expect(
        (await scoped.sessions.byId(visibleReceiver.id))
            .fold((value) => value?.id, (_) => 'failure'),
        visibleReceiver.id,
      );
      expect(
        (await scoped.sessions.byId(visibleSender.id))
            .fold((value) => value?.id, (_) => 'failure'),
        visibleSender.id,
      );
    });

    test('answers a hidden sender or receiver as absent', () async {
      for (final id in [hiddenReceiver.id, hiddenSender.id]) {
        expect(
          await scoped.sessions.byId(id),
          isA<Ok<PayjoinSession?, PayjoinFailure>>().having(
            (ok) => ok.value,
            'value',
            isNull,
          ),
        );
      }
    });

    test('reports an unreadable membership, never an absence', () async {
      view.failure = const PayjoinStorageFailure('membership');

      expect(
        await scoped.sessions.byId(visibleReceiver.id),
        isA<Err<PayjoinSession?, PayjoinFailure>>().having(
          (err) => err.failure,
          'failure',
          isA<PayjoinStorageFailure>(),
        ),
      );
    });

    test('follows a view switch', () async {
      view.wallets
        ..clear()
        ..add(_hiddenWallet);

      expect(
        (await scoped.sessions.byId(visibleReceiver.id))
            .fold((value) => value, (_) => 'failure'),
        isNull,
      );
      expect(
        (await scoped.sessions.byId(hiddenReceiver.id))
            .fold((value) => value?.id, (_) => 'failure'),
        hiddenReceiver.id,
      );
    });
  });

  group('by transaction id and list', () {
    test('keep only the sessions of held wallets', () async {
      final byTxid = await scoped.sessions.byTransactionId(_txid);
      expect(
        byTxid.fold((value) => value.map((s) => s.id).toSet(), (_) => null),
        {visibleReceiver.id, visibleSender.id},
      );

      final all = await scoped.sessions.list(PayjoinSessionFilter());
      expect(all.fold((value) => value.map((s) => s.id).toSet(), (_) => null), {
        visibleReceiver.id,
        visibleSender.id,
      });
    });

    test('a hidden wallet has no sessions and is not even read', () async {
      final listed = await scoped.sessions.list(
        PayjoinSessionFilter(walletId: _hiddenWallet),
      );

      expect(listed.fold((value) => value, (_) => null), isEmpty);
      expect(installation.calls, isNot(contains('list')));
    });

    test('an unreadable membership fails the answer', () async {
      view.failure = const PayjoinStorageFailure('membership');

      expect(
        await scoped.sessions.byTransactionId(_txid),
        isA<Err<List<PayjoinSession>, PayjoinFailure>>(),
      );
      expect(
        await scoped.sessions.list(PayjoinSessionFilter()),
        isA<Err<List<PayjoinSession>, PayjoinFailure>>(),
      );
    });
  });

  group('watch', () {
    test('drops the updates of hidden sessions, in order', () async {
      final heard = <String>[];
      final done = Completer<void>();
      final subscription = scoped.sessions.watch().listen((event) {
        heard.add(event.fold((value) => value.id, (_) => 'failure'));
        if (heard.length == 2) done.complete();
      });
      addTearDown(subscription.cancel);

      installation.updates
        ..add(Ok(hiddenReceiver))
        ..add(Ok(visibleReceiver))
        ..add(Ok(hiddenSender))
        ..add(Ok(visibleSender));
      await done.future;

      expect(heard, [visibleReceiver.id, visibleSender.id]);
    });

    test('reports an unreadable membership in place of the update', () async {
      view.failure = const PayjoinStorageFailure('membership');
      final first = scoped.sessions.watch().first;

      installation.updates.add(Ok(hiddenReceiver));

      expect(
        await first,
        isA<Err<PayjoinSession, PayjoinFailure>>().having(
          (err) => err.failure,
          'failure',
          isA<PayjoinStorageFailure>(),
        ),
      );
    });
  });

  group('resume and broadcast of a sender', () {
    test('reach a held session', () async {
      expect(
        await scoped.sender.retryProposal(visibleSender.id),
        isA<Ok<PayjoinSession, PayjoinFailure>>(),
      );
      expect(
        await scoped.sender.broadcastOriginal(visibleSender.id),
        isA<Ok<PayjoinSession, PayjoinFailure>>(),
      );
      expect(
        await scoped.sender.canBroadcastOriginal(visibleSender.id),
        isA<Ok<bool, PayjoinFailure>>().having((ok) => ok.value, 'value', true),
      );
      expect(
        await scoped.sessions.visibleTransaction(visibleSender.id),
        isA<Ok<String?, PayjoinFailure>>().having(
          (ok) => ok.value,
          'value',
          _txid,
        ),
      );
    });

    test('answer a hidden session as an absent one, untouched', () async {
      expect(
        await scoped.sender.retryProposal(hiddenSender.id),
        isA<Err<PayjoinSession, PayjoinFailure>>().having(
          (err) => err.failure,
          'failure',
          isA<PayjoinSessionNotFoundFailure>(),
        ),
      );
      expect(
        await scoped.sender.broadcastOriginal(hiddenReceiver.id),
        isA<Err<PayjoinSession, PayjoinFailure>>().having(
          (err) => err.failure,
          'failure',
          isA<PayjoinSessionNotFoundFailure>(),
        ),
      );
      expect(
        await scoped.sender.canBroadcastOriginal(hiddenSender.id),
        isA<Ok<bool, PayjoinFailure>>().having(
          (ok) => ok.value,
          'value',
          false,
        ),
      );
      expect(
        await scoped.sessions.visibleTransaction(hiddenSender.id),
        isA<Ok<String?, PayjoinFailure>>().having(
          (ok) => ok.value,
          'value',
          isNull,
        ),
      );
      expect(await scoped.receiver.cancel(hiddenReceiver.id), isA<Ok>());
      expect(installation.calls, isEmpty);
    });

    test('an unreadable membership stops the command', () async {
      view.failure = const PayjoinStorageFailure('membership');

      expect(
        await scoped.sender.broadcastOriginal(visibleSender.id),
        isA<Err<PayjoinSession, PayjoinFailure>>().having(
          (err) => err.failure,
          'failure',
          isA<PayjoinStorageFailure>(),
        ),
      );
      expect(
        await scoped.receiver.cancel(visibleReceiver.id),
        isA<Err<void, PayjoinFailure>>(),
      );
      expect(installation.calls, isEmpty);
    });
  });

  group('create', () {
    StartPayjoinSender sender(String walletId) => StartPayjoinSender(
      walletId: walletId,
      network: BitcoinNetwork.testnet,
      bip21Uri: 'bitcoin:new?pj=x',
      unsignedOriginalPsbt: 'psbt',
      amount: Sats(BigInt.from(1000)),
      feeRate: FeeRate(2),
    );
    StartPayjoinReceiver receiver(String walletId) => StartPayjoinReceiver(
      walletId: walletId,
      network: BitcoinNetwork.testnet,
      address: 'tb1q',
    );

    test('starts sessions for a held wallet', () async {
      expect(
        await scoped.sender.start(sender(_visibleWallet)),
        isA<Ok<PayjoinSenderSession, PayjoinFailure>>(),
      );
      expect(
        await scoped.receiver.start(receiver(_visibleWallet)),
        isA<Ok<PayjoinReceiverSession, PayjoinFailure>>(),
      );
    });

    test('refuses a hidden wallet as an unavailable one', () async {
      expect(
        await scoped.sender.start(sender(_hiddenWallet)),
        isA<Err<PayjoinSenderSession, PayjoinFailure>>().having(
          (err) => err.failure,
          'failure',
          isA<PayjoinWalletUnavailableFailure>(),
        ),
      );
      expect(
        await scoped.receiver.start(receiver(_hiddenWallet)),
        isA<Err<PayjoinReceiverSession, PayjoinFailure>>().having(
          (err) => err.failure,
          'failure',
          isA<PayjoinWalletUnavailableFailure>(),
        ),
      );
      expect(installation.calls, isEmpty);
    });

    test('an unreadable membership refuses the start', () async {
      view.failure = const PayjoinStorageFailure('membership');

      expect(
        await scoped.receiver.start(receiver(_visibleWallet)),
        isA<Err<PayjoinReceiverSession, PayjoinFailure>>().having(
          (err) => err.failure,
          'failure',
          isA<PayjoinStorageFailure>(),
        ),
      );
      expect(installation.calls, isEmpty);
    });
  });

  group('installation-wide', () {
    test('hidden sessions keep their input reservations', () async {
      final reservations = await scoped.sessions.inputReservations();
      expect(
        reservations.fold(
          (value) => value.map((r) => r.sessionId).toSet(),
          (_) => null,
        ),
        containsAll([hiddenReceiver.id, hiddenSender.id]),
      );

      final outpoints = await scoped.sessions.reservedOutpoints(
        network: BitcoinNetwork.testnet,
      );
      expect(
        outpoints.fold((value) => value, (_) => null),
        contains((txId: hiddenSender.id, vout: 0)),
      );
    });

    test('the engine keeps resuming every session', () async {
      final resumed = <String>[];
      final lifecycle = _Lifecycle(installation.payjoin, () async {
        // The engine replays every stored session, hidden ones included.
        resumed.addAll(installation.sessions.keys);
      });
      final runtime = RecoverablePayjoin(() async => Ok(lifecycle));
      addTearDown(runtime.dispose);
      final foreground = runtime.payjoin.scopedTo(view);

      expect(await runtime.resume(), isA<Ok<void, PayjoinFailure>>());

      expect(resumed, containsAll([hiddenReceiver.id, hiddenSender.id]));
      expect(
        (await foreground.sessions.byId(hiddenReceiver.id))
            .fold((value) => value, (_) => 'failure'),
        isNull,
      );
    });
  });
}

final class _Lifecycle implements PayjoinLifecycle {
  @override
  final Payjoin payjoin;
  final Future<void> Function() _resume;

  _Lifecycle(this.payjoin, this._resume);

  @override
  Future<Result<void, PayjoinFailure>> resume() async {
    await _resume();
    return const Ok(null);
  }

  @override
  Future<void> dispose() async {}

  @override
  Future<void> suspend() async {}

  @override
  void reopen() {}
}
