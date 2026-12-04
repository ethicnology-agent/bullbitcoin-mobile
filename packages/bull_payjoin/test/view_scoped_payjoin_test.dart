import 'dart:async';

import 'package:bull_payjoin/bull_payjoin.dart';
import 'package:bull_payjoin/testing.dart';
import 'package:primitives/primitives.dart';
import 'package:test/test.dart';

const _visibleWallet = 'visible-wallet';
const _hiddenWallet = 'hidden-wallet';
const _txid = 'aa';

final _createdAt = DateTime.utc(2026, 12, 3);

PayjoinReceiverSession _receiver(
  String id,
  String walletId, {
  BitcoinNetwork network = BitcoinNetwork.testnet,
  bool hasOriginal = false,
}) => PayjoinReceiverSession(
  status: PayjoinStatus.requested,
  id: id,
  network: network,
  walletId: walletId,
  createdAt: _createdAt,
  expiresAt: _createdAt.add(const Duration(hours: 1)),
  payjoinUri: 'bitcoin:tb1q?pj=$id',
  originalTransactionId: _txid,
  hasOriginalTransaction: hasOriginal,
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
/// reached it. Like the engine, an id-only lookup that names sessions on
/// several networks is refused.
final class _Installation implements PayjoinSender, PayjoinSessions {
  final List<PayjoinSession> sessions;
  final calls = <String>[];

  /// Runs after each settled receiver, to switch the view in between.
  void Function()? afterSettle;
  final updates =
      StreamController<Result<PayjoinSession, PayjoinFailure>>.broadcast();

  _Installation(Iterable<PayjoinSession> values) : sessions = [...values];

  @override
  Future<PayjoinWalletHold> walletDeletionHold(Set<String> walletIds) async =>
      sessions.any((session) => walletIds.contains(session.walletId))
      ? PayjoinWalletHold.held
      : PayjoinWalletHold.none;

  Payjoin get payjoin => Payjoin(
    sender: this,
    receiver: _ReceiverRole(this),
    sessions: this,
    policy: _PolicyRole(this),
    diagnostics: Payjoin.unavailable(const PayjoinUnavailableFailure())
        .diagnostics,
  );

  PayjoinSession? _find(String id, BitcoinNetwork? network) {
    final matches = [
      for (final value in sessions)
        if (value.id == id && (network == null || value.network == network))
          value,
    ];
    if (matches.length > 1) throw StateError('ambiguous');
    return matches.firstOrNull;
  }

  @override
  Future<Result<PayjoinSession?, PayjoinFailure>> byId(
    String id, {
    BitcoinNetwork? network,
  }) async {
    try {
      return Ok(_find(id, network));
    } on StateError {
      return const Err(PayjoinStorageFailure('Session lookup failed'));
    }
  }

  @override
  Future<Result<List<PayjoinSession>, PayjoinFailure>> byTransactionId(
    String transactionId,
  ) async => Ok([
    for (final value in sessions)
      if (value.originalTransactionId == transactionId) value,
  ]);

  @override
  Future<Result<List<PayjoinSession>, PayjoinFailure>> list(
    PayjoinSessionFilter filter,
  ) async {
    calls.add('list');
    return Ok([
      for (final value in sessions)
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
  }) async => Ok({
    for (final value in sessions)
      if (value.network == network) (txId: value.id, vout: 0),
  });

  @override
  Future<Result<List<PayjoinInputReservation>, PayjoinFailure>>
  inputReservations() async => Ok([
    for (final value in sessions)
      PayjoinInputReservation(
        outpoint: (txId: value.id, vout: 0),
        sessionId: value.id,
        role: PayjoinParty.recipient,
        walletId: value.walletId,
        network: value.network,
        status: value.status,
      ),
  ]);

  Result<T, PayjoinFailure> _command<T>(
    String name,
    String id,
    BitcoinNetwork? network,
    T Function(PayjoinSession? session) answer,
  ) {
    try {
      final session = _find(id, network);
      calls.add('$name $id ${session?.network.name}');
      return Ok(answer(session));
    } on StateError {
      calls.add('$name $id ambiguous');
      return const Err(PayjoinStorageFailure('Session lookup failed'));
    }
  }

  @override
  Future<Result<String?, PayjoinFailure>> visibleTransaction(
    String id, {
    BitcoinNetwork? network,
  }) async => _command('visibleTransaction', id, network, (_) => _txid);

  @override
  Future<Result<PayjoinSenderSession, PayjoinFailure>> start(
    StartPayjoinSender request,
  ) async {
    calls.add('start sender ${request.walletId}');
    return Ok(_sender(request.bip21Uri, request.walletId));
  }

  @override
  Future<Result<PayjoinSession, PayjoinFailure>> broadcastOriginal(
    String id, {
    BitcoinNetwork? network,
  }) async => _command(
    'broadcast',
    id,
    network,
    (session) => session ?? _receiver(id, _visibleWallet),
  );

  @override
  Future<Result<PayjoinSession, PayjoinFailure>> retryProposal(
    String id, {
    BitcoinNetwork? network,
  }) async => _command(
    'retry',
    id,
    network,
    (session) => session ?? _receiver(id, _visibleWallet),
  );

  @override
  Future<Result<bool, PayjoinFailure>> canBroadcastOriginal(
    String id, {
    BitcoinNetwork? network,
  }) async => _command('canBroadcast', id, network, (_) => true);

  /// Like the engine, [admit] is asked just before the effect.
  Future<Result<void, PayjoinFailure>> cancel(
    String id, {
    BitcoinNetwork? network,
    PayjoinSettleAdmission? admit,
  }) async {
    final PayjoinSession? session;
    try {
      session = _find(id, network);
    } on StateError {
      calls.add('cancel $id ambiguous');
      return const Err(PayjoinStorageFailure('Session lookup failed'));
    }
    if (session == null) return const Ok(null);
    if (admit != null && !await admit(session.walletId)) {
      calls.add('cancel $id refused');
      return const Ok(null);
    }
    calls.add('cancel $id ${session.network.name}');
    afterSettle?.call();
    return const Ok(null);
  }

  Future<Result<void, PayjoinFailure>> disableAll() async {
    calls.add('disableAll');
    return const Ok(null);
  }
}

/// The receiver role over [_Installation], whose `start` is the sender's.
final class _ReceiverRole implements PayjoinReceiver {
  final _Installation _installation;

  _ReceiverRole(this._installation);

  @override
  Future<Result<PayjoinReceiverSession, PayjoinFailure>> start(
    StartPayjoinReceiver request,
  ) async {
    _installation.calls.add('start receiver ${request.walletId}');
    return Ok(_receiver('new', request.walletId));
  }

  @override
  Future<Result<void, PayjoinFailure>> cancel(
    String id, {
    BitcoinNetwork? network,
    PayjoinSettleAdmission? admit,
  }) => _installation.cancel(id, network: network, admit: admit);

  @override
  Future<Result<void, PayjoinFailure>> disableAll() =>
      _installation.disableAll();
}

/// A view that holds every wallet for its first [heldChecks] membership
/// checks, then none: a switch landing between two checks.
final class _SwitchingView implements PayjoinViewScope {
  int heldChecks;

  _SwitchingView({required this.heldChecks});

  @override
  PayjoinViewScope capture() => this;

  @override
  bool get isCurrent => true;

  @override
  Future<Result<bool, PayjoinFailure>> holdsWallet(String walletId) async =>
      Ok(heldChecks-- > 0);
}

/// The policy over [_Installation]: records each switch and the wallets
/// whose receivers it settles.
final class _PolicyRole implements PayjoinPolicyAccess {
  final _Installation _installation;

  _PolicyRole(this._installation);

  @override
  Future<Result<PayjoinPolicy, PayjoinFailure>> load() async =>
      Ok(PayjoinPolicy.defaults());

  @override
  Stream<Result<PayjoinPolicy, PayjoinFailure>> watch() =>
      Stream.value(Ok(PayjoinPolicy.defaults()));

  @override
  Future<Result<PayjoinPolicy, PayjoinFailure>> setActionEnabled(
    PayjoinAction action, {
    required bool enabled,
    Set<String>? settleWalletIds,
    PayjoinSettleAdmission? admitSettle,
  }) async {
    _installation.calls.add(
      'policy ${action.name} $enabled '
      '${settleWalletIds == null ? 'all' : (settleWalletIds.toList()..sort())}',
    );
    // Like the engine's sweep: each receiver in turn, admitted just before
    // it is settled, and a refusal ends the sweep.
    if (!enabled) {
      for (final receiver
          in _installation.sessions.whereType<PayjoinReceiverSession>()) {
        if (settleWalletIds != null &&
            !settleWalletIds.contains(receiver.walletId)) {
          continue;
        }
        if (admitSettle != null && !await admitSettle(receiver.walletId)) {
          _installation.calls.add('settle ${receiver.id} refused');
          break;
        }
        _installation.calls.add('settle ${receiver.id}');
        _installation.afterSettle?.call();
      }
    }
    return Ok(PayjoinPolicy.defaults());
  }

  @override
  Future<Result<PayjoinPolicy, PayjoinFailure>> setMinimumAmount(Sats amount) =>
      throw UnimplementedError();

  @override
  Future<Result<PayjoinPolicy, PayjoinFailure>> setSessionLifetime(
    Duration lifetime,
  ) => throw UnimplementedError();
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

  test('only a held wallet can block deletion in the view', () async {
    expect(
      await scoped.sessions.walletDeletionHold({_visibleWallet, _hiddenWallet}),
      PayjoinWalletHold.held,
    );
    expect(
      await scoped.sessions.walletDeletionHold({_hiddenWallet}),
      PayjoinWalletHold.none,
    );
    view.failure = const PayjoinStorageFailure('membership');
    expect(
      await scoped.sessions.walletDeletionHold({_visibleWallet}),
      PayjoinWalletHold.unknown,
    );
  });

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

  group('reservations', () {
    test('the scoped role shows only the view\'s reservations', () async {
      final reservations = await scoped.sessions.inputReservations();
      expect(
        reservations.fold(
          (value) => value.map((r) => r.sessionId).toSet(),
          (_) => null,
        ),
        {visibleReceiver.id, visibleSender.id},
      );

      final outpoints = await scoped.sessions.reservedOutpoints(
        network: BitcoinNetwork.testnet,
      );
      expect(outpoints.fold((value) => value, (_) => null), {
        (txId: visibleReceiver.id, vout: 0),
        (txId: visibleSender.id, vout: 0),
      });
    });

    test('an unreadable membership fails the reservations', () async {
      view.failure = const PayjoinStorageFailure('membership');

      expect(
        await scoped.sessions.inputReservations(),
        isA<Err<List<PayjoinInputReservation>, PayjoinFailure>>(),
      );
      expect(
        await scoped.sessions.reservedOutpoints(
          network: BitcoinNetwork.testnet,
        ),
        isA<Err<Set<Outpoint>, PayjoinFailure>>(),
      );
    });

    test('the unscoped role still holds hidden reservations', () async {
      // The composition root hands Sync the unscoped role for coin safety;
      // scoping the public roles must leave it whole.
      final foreground = installation.payjoin.scopedTo(view);
      final unscoped = installation.payjoin.sessions;

      expect(
        (await foreground.sessions.inputReservations()).fold(
          (value) => value.map((r) => r.sessionId).toSet(),
          (_) => null,
        ),
        isNot(contains(hiddenReceiver.id)),
      );
      expect(
        (await unscoped.inputReservations()).fold(
          (value) => value.map((r) => r.sessionId).toSet(),
          (_) => null,
        ),
        containsAll([hiddenReceiver.id, hiddenSender.id]),
      );
      expect(
        (await unscoped.reservedOutpoints(network: BitcoinNetwork.testnet))
            .fold((value) => value, (_) => null),
        contains((txId: hiddenSender.id, vout: 0)),
      );
    });
  });

  group('settling receivers', () {
    late PayjoinReceiverSession hiddenHoldingOriginal;

    setUp(() {
      hiddenHoldingOriginal = _receiver(
        'hiddenorig000001',
        _hiddenWallet,
        hasOriginal: true,
      );
      installation.sessions.add(hiddenHoldingOriginal);
    });

    test('disableAll settles only the view\'s receivers', () async {
      expect(await scoped.receiver.disableAll(), isA<Ok>());

      expect(installation.calls.where((c) => c.startsWith('cancel')), [
        'cancel ${visibleReceiver.id} testnet',
      ]);
      expect(installation.calls, isNot(contains('disableAll')));
    });

    test('turning receive off settles only the view\'s receivers', () async {
      expect(
        await scoped.policy.setActionEnabled(
          PayjoinAction.receive,
          enabled: false,
        ),
        isA<Ok>(),
      );

      expect(installation.calls.where((c) => c.startsWith('policy')), [
        'policy receive false [$_visibleWallet]',
      ]);
      expect(installation.calls.where((c) => c.startsWith('settle')), [
        'settle ${visibleReceiver.id}',
      ]);
      expect(installation.calls.where((c) => c.startsWith('cancel')), isEmpty);
    });

    group('a view switch between two receivers', () {
      final second = _receiver('secondrecv000001', 'second-wallet');

      setUp(() {
        installation.sessions.add(second);
        view.wallets.add('second-wallet');
        // The user switches to another view once the first one is settled.
        installation.afterSettle = () => view.wallets
          ..clear()
          ..add(_hiddenWallet);
      });

      test('stops disableAll before the next receiver', () async {
        expect(await scoped.receiver.disableAll(), isA<Ok>());

        expect(installation.calls.where((c) => c.startsWith('cancel')), [
          'cancel ${visibleReceiver.id} testnet',
          'cancel ${second.id} refused',
        ]);
      });

      test('stops the policy sweep before the next receiver', () async {
        expect(
          await scoped.policy.setActionEnabled(
            PayjoinAction.receive,
            enabled: false,
          ),
          isA<Ok>(),
        );

        expect(installation.calls.where((c) => c.startsWith('settle')), [
          'settle ${visibleReceiver.id}',
          'settle ${second.id} refused',
        ]);
      });

      test('an unreadable membership stops and fails the sweep', () async {
        installation.afterSettle = () =>
            view.failure = const PayjoinStorageFailure('membership');

        expect(await scoped.receiver.disableAll(), isA<Err>());
        expect(installation.calls.where((c) => c.startsWith('cancel')), [
          'cancel ${visibleReceiver.id} testnet',
          'cancel ${second.id} refused',
        ]);
      });
    });

    test(
      'a switch during the caller\'s admission leaves the receiver',
      () async {
        final result = await scoped.receiver.cancel(
          visibleReceiver.id,
          admit: (_) async {
            view.wallets.clear();
            return true;
          },
        );

        expect(result, isA<Ok>());
        expect(installation.calls, ['cancel ${visibleReceiver.id} refused']);
      },
    );

    test('a switch while a cancel waits leaves the receiver', () async {
      // The view holds the wallet at the entry check, then switches away.
      final switching = _SwitchingView(heldChecks: 1);
      final cancelling = installation.payjoin.scopedTo(switching);

      expect(await cancelling.receiver.cancel(visibleReceiver.id), isA<Ok>());
      expect(installation.calls, ['cancel ${visibleReceiver.id} refused']);
    });
    test('a view without receivers settles none', () async {
      view.wallets.clear();

      expect(
        await scoped.policy.setActionEnabled(PayjoinAction.buy, enabled: false),
        isA<Ok>(),
      );
      expect(await scoped.receiver.disableAll(), isA<Ok>());

      expect(installation.calls.where((c) => c.startsWith('policy')), [
        'policy buy false []',
      ]);
      expect(installation.calls.where((c) => c.startsWith('cancel')), isEmpty);
    });

    test('an unreadable membership changes nothing', () async {
      view.failure = const PayjoinStorageFailure('membership');

      expect(
        await scoped.policy.setActionEnabled(
          PayjoinAction.receive,
          enabled: false,
        ),
        isA<Err>(),
      );
      expect(await scoped.receiver.disableAll(), isA<Err>());
      expect(installation.calls, everyElement('list'));
    });
  });

  group('an id shared with a hidden session on another network', () {
    late PayjoinReceiverSession visibleMainnet;
    late PayjoinReceiverSession hiddenTestnet;

    setUp(() {
      visibleMainnet = _receiver(
        'sharedid00000001',
        _visibleWallet,
        network: BitcoinNetwork.mainnet,
      );
      hiddenTestnet = _receiver(
        'sharedid00000001',
        _hiddenWallet,
        hasOriginal: true,
      );
      installation.sessions
        ..add(visibleMainnet)
        ..add(hiddenTestnet);
    });

    test('resolves to the visible session', () async {
      final found = await scoped.sessions.byId(visibleMainnet.id);

      expect(
        found.fold((value) => value?.network, (_) => 'failure'),
        BitcoinNetwork.mainnet,
      );
    });

    test('addresses every command to the visible session\'s network', () async {
      final id = visibleMainnet.id;
      expect(await scoped.sender.broadcastOriginal(id), isA<Ok>());
      expect(await scoped.sender.retryProposal(id), isA<Ok>());
      expect(await scoped.sender.canBroadcastOriginal(id), isA<Ok>());
      expect(await scoped.sessions.visibleTransaction(id), isA<Ok>());
      expect(await scoped.receiver.cancel(id), isA<Ok>());

      expect(installation.calls, [
        'broadcast $id mainnet',
        'retry $id mainnet',
        'canBroadcast $id mainnet',
        'visibleTransaction $id mainnet',
        'cancel $id mainnet',
      ]);
    });

    test('is absent once the view no longer holds it', () async {
      view.wallets.clear();

      expect(
        (await scoped.sessions.byId(visibleMainnet.id))
            .fold((value) => value, (_) => 'failure'),
        isNull,
      );
      expect(await scoped.receiver.cancel(visibleMainnet.id), isA<Ok>());
      expect(installation.calls, isEmpty);
    });

    test('two visible sessions sharing the id stay ambiguous', () async {
      view.wallets.add(_hiddenWallet);

      expect(
        await scoped.sessions.byId(visibleMainnet.id),
        isA<Err<PayjoinSession?, PayjoinFailure>>(),
      );
      expect(
        (await scoped.sessions.byId(
          visibleMainnet.id,
          network: BitcoinNetwork.testnet,
        )).fold((value) => value?.walletId, (_) => 'failure'),
        _hiddenWallet,
      );
    });
  });

  group('installation-wide', () {
    test('the engine keeps resuming every session', () async {
      final resumed = <String>[];
      final lifecycle = _Lifecycle(installation.payjoin, () async {
        // The engine replays every stored session, hidden ones included.
        resumed.addAll(installation.sessions.map((value) => value.id));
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
