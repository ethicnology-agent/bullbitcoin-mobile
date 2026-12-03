import 'package:bull_payjoin/src/domain/payjoin_failure.dart';
import 'package:bull_payjoin/src/domain/payjoin_requests.dart';
import 'package:bull_payjoin/src/domain/payjoin_session.dart';
import 'package:bull_payjoin/src/domain/payjoin_view_scope.dart';
import 'package:bull_payjoin/src/public/payjoin_roles.dart';
import 'package:primitives/primitives.dart';

/// Answers whether the session [id] names is visible in the open view: `null`
/// when it is absent or belongs to a wallet the view does not hold.
Future<Result<PayjoinSession?, PayjoinFailure>> _visibleById(
  PayjoinSessions sessions,
  PayjoinViewScope view,
  String id,
) async {
  final PayjoinSession? session;
  switch (await sessions.byId(id)) {
    case Ok(:final value):
      session = value;
    case Err(:final failure):
      return Err(failure);
  }
  if (session == null) return const Ok(null);
  return switch (await view.holdsWallet(session.walletId)) {
    Ok(value: true) => Ok(session),
    Ok(value: false) => const Ok(null),
    Err(:final failure) => Err(failure),
  };
}

/// Keeps the sessions of [values] whose wallet [view] holds, asking once per
/// wallet. Any unreadable membership fails the whole answer.
Future<Result<List<PayjoinSession>, PayjoinFailure>> _visibleOf(
  PayjoinViewScope view,
  List<PayjoinSession> values,
) async {
  final held = <String, bool>{};
  for (final walletId in values.map((value) => value.walletId).toSet()) {
    switch (await view.holdsWallet(walletId)) {
      case Ok(:final value):
        held[walletId] = value;
      case Err(:final failure):
        return Err(failure);
    }
  }
  return Ok([
    for (final value in values)
      if (held[value.walletId] ?? false) value,
  ]);
}

/// Refuses [walletId] exactly as an absent wallet when [view] does not hold
/// it; `null` lets the command go ahead.
Future<PayjoinFailure?> _refuseHiddenWallet(
  PayjoinViewScope view,
  String walletId,
) async => switch (await view.holdsWallet(walletId)) {
  Ok(value: true) => null,
  Ok(value: false) => const PayjoinWalletUnavailableFailure(
    'Wallet unavailable',
  ),
  Err(:final failure) => failure,
};

/// The sender role as the open view sees it: commands on a session of a
/// wallet the view does not hold answer as for an absent session.
final class ViewScopedPayjoinSender implements PayjoinSender {
  final PayjoinSender _sender;
  final PayjoinSessions _sessions;
  final PayjoinViewScope _view;

  const ViewScopedPayjoinSender(this._sender, this._sessions, this._view);

  @override
  Future<Result<PayjoinSenderSession, PayjoinFailure>> start(
    StartPayjoinSender request,
  ) async {
    final refused = await _refuseHiddenWallet(_view, request.walletId);
    if (refused != null) return Err(refused);
    return _sender.start(request);
  }

  @override
  Future<Result<PayjoinSession, PayjoinFailure>> broadcastOriginal(
    String sessionId,
  ) async => switch (await _visibleById(_sessions, _view, sessionId)) {
    Ok(value: null) => const Err(
      PayjoinSessionNotFoundFailure('Session not found'),
    ),
    Ok() => await _sender.broadcastOriginal(sessionId),
    Err(:final failure) => Err(failure),
  };

  @override
  Future<Result<PayjoinSession, PayjoinFailure>> retryProposal(
    String sessionId,
  ) async => switch (await _visibleById(_sessions, _view, sessionId)) {
    Ok(value: null) => const Err(
      PayjoinSessionNotFoundFailure('Session not found'),
    ),
    Ok() => await _sender.retryProposal(sessionId),
    Err(:final failure) => Err(failure),
  };

  @override
  Future<Result<bool, PayjoinFailure>> canBroadcastOriginal(
    String sessionId,
  ) async => switch (await _visibleById(_sessions, _view, sessionId)) {
    Ok(value: null) => const Ok(false),
    Ok() => await _sender.canBroadcastOriginal(sessionId),
    Err(:final failure) => Err(failure),
  };
}

/// The receiver role as the open view sees it.
final class ViewScopedPayjoinReceiver implements PayjoinReceiver {
  final PayjoinReceiver _receiver;
  final PayjoinSessions _sessions;
  final PayjoinViewScope _view;

  const ViewScopedPayjoinReceiver(this._receiver, this._sessions, this._view);

  @override
  Future<Result<PayjoinReceiverSession, PayjoinFailure>> start(
    StartPayjoinReceiver request,
  ) async {
    final refused = await _refuseHiddenWallet(_view, request.walletId);
    if (refused != null) return Err(refused);
    return _receiver.start(request);
  }

  /// Cancelling an absent session is a no-op; a hidden one is left running.
  @override
  Future<Result<void, PayjoinFailure>> cancel(String sessionId) async =>
      switch (await _visibleById(_sessions, _view, sessionId)) {
        Ok(value: null) => const Ok(null),
        Ok() => await _receiver.cancel(sessionId),
        Err(:final failure) => Err(failure),
      };

  /// Disabling Payjoin receive is an installation-wide policy: it settles
  /// every receiver, as the policy switch it follows applies to every view.
  @override
  Future<Result<void, PayjoinFailure>> disableAll() => _receiver.disableAll();
}

/// The session reads as the open view sees them. Reservations stay
/// installation-wide: a hidden session still holds its inputs, and coin
/// selection must keep honouring them.
final class ViewScopedPayjoinSessions implements PayjoinSessions {
  final PayjoinSessions _sessions;
  final PayjoinViewScope _view;

  const ViewScopedPayjoinSessions(this._sessions, this._view);

  @override
  Future<Result<PayjoinSession?, PayjoinFailure>> byId(String sessionId) =>
      _visibleById(_sessions, _view, sessionId);

  @override
  Future<Result<List<PayjoinSession>, PayjoinFailure>> byTransactionId(
    String transactionId,
  ) async => switch (await _sessions.byTransactionId(transactionId)) {
    Ok(:final value) => await _visibleOf(_view, value),
    Err(:final failure) => Err(failure),
  };

  @override
  Future<Result<List<PayjoinSession>, PayjoinFailure>> list(
    PayjoinSessionFilter filter,
  ) async {
    final walletId = filter.walletId;
    if (walletId != null) {
      switch (await _view.holdsWallet(walletId)) {
        case Ok(value: false):
          return const Ok([]);
        case Err(:final failure):
          return Err(failure);
        case Ok():
          break;
      }
    }
    return switch (await _sessions.list(filter)) {
      Ok(:final value) => await _visibleOf(_view, value),
      Err(:final failure) => Err(failure),
    };
  }

  /// Updates of hidden sessions are dropped; an unreadable membership is
  /// reported in their place.
  @override
  Stream<Result<PayjoinSession, PayjoinFailure>> watch({
    Set<String>? sessionIds,
    BitcoinNetwork? network,
  }) => _sessions
      .watch(sessionIds: sessionIds, network: network)
      .asyncMap<Result<PayjoinSession, PayjoinFailure>?>(
        (event) async => switch (event) {
          Ok(:final value) => switch (await _view.holdsWallet(value.walletId)) {
            Ok(value: true) => event,
            Ok(value: false) => null,
            Err(:final failure) => Err(failure),
          },
          Err() => event,
        },
      )
      .where((event) => event != null)
      .cast<Result<PayjoinSession, PayjoinFailure>>();

  @override
  Future<Result<Set<Outpoint>, PayjoinFailure>> reservedOutpoints({
    required BitcoinNetwork network,
  }) => _sessions.reservedOutpoints(network: network);

  @override
  Future<Result<String?, PayjoinFailure>> visibleTransaction(
    String sessionId,
  ) async => switch (await _visibleById(_sessions, _view, sessionId)) {
    Ok(value: null) => const Ok(null),
    Ok() => await _sessions.visibleTransaction(sessionId),
    Err(:final failure) => Err(failure),
  };

  @override
  Future<Result<List<PayjoinInputReservation>, PayjoinFailure>>
  inputReservations() => _sessions.inputReservations();
}
