import 'package:bull_payjoin/src/domain/payjoin_failure.dart';
import 'package:bull_payjoin/src/domain/payjoin_policy.dart';
import 'package:bull_payjoin/src/domain/payjoin_requests.dart';
import 'package:bull_payjoin/src/domain/payjoin_session.dart';
import 'package:bull_payjoin/src/domain/payjoin_view_scope.dart';
import 'package:bull_payjoin/src/public/payjoin_roles.dart';
import 'package:primitives/primitives.dart';

const _viewUnavailable = PayjoinStorageFailure('Wallet view unavailable');

final _payjoinNetworks = [
  for (final network in BitcoinNetwork.values)
    if (NetworkCapabilities.supports(network, NetworkCapability.payjoin))
      network,
];

/// The session [id] names in the open view: `null` when it is absent or
/// belongs to a wallet the view does not hold.
///
/// An id is only unique within its network, so every network is read on its
/// own and only the sessions the view holds are kept: a hidden session
/// sharing the id never makes the lookup ambiguous. The returned session
/// carries the network the following command must address.
Future<Result<PayjoinSession?, PayjoinFailure>> _visibleById(
  PayjoinSessions sessions,
  PayjoinViewScope view,
  String id, {
  BitcoinNetwork? network,
}) async {
  final found = <PayjoinSession>[];
  for (final candidate in network == null ? _payjoinNetworks : [network]) {
    switch (await sessions.byId(id, network: candidate)) {
      case Ok(:final value?):
        found.add(value);
      case Ok():
        break;
      case Err(:final failure):
        return Err(failure);
    }
  }
  final List<PayjoinSession> visible;
  switch (await _visibleOf(view, found)) {
    case Ok(:final value):
      visible = value;
    case Err(:final failure):
      return Err(failure);
  }
  if (visible.length > 1) {
    return const Err(PayjoinStorageFailure('Session lookup failed'));
  }
  return Ok(visible.firstOrNull);
}

/// Keeps the sessions of [values] whose wallet [view] holds, asking once per
/// wallet. Any unreadable membership fails the whole answer.
Future<Result<List<T>, PayjoinFailure>> _visibleOf<T>(
  PayjoinViewScope view,
  List<T> values, {
  String Function(T value)? walletOf,
}) async {
  final wallet = walletOf ?? (T value) => (value as PayjoinSession).walletId;
  final held = <String, bool>{};
  for (final walletId in values.map(wallet).toSet()) {
    switch (await view.holdsWallet(walletId)) {
      case Ok(:final value):
        held[walletId] = value;
      case Err(:final failure):
        return Err(failure);
    }
  }
  if (!view.isCurrent) return const Err(_viewUnavailable);
  return Ok([
    for (final value in values)
      if (held[wallet(value)] ?? false) value,
  ]);
}

/// The unfinished receivers of the wallets [view] holds.
Future<Result<List<PayjoinReceiverSession>, PayjoinFailure>> _visibleReceivers(
  PayjoinSessions sessions,
  PayjoinViewScope view,
) async {
  final List<PayjoinReceiverSession> receivers;
  switch (await sessions.list(PayjoinSessionFilter(ongoingOnly: true))) {
    case Ok(:final value):
      receivers = value.whereType<PayjoinReceiverSession>().toList();
    case Err(:final failure):
      return Err(failure);
  }
  return _visibleOf(view, receivers);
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
/// wallet the view does not hold answer as for an absent session, and a held
/// session is addressed on its own network.
final class ViewScopedPayjoinSender implements PayjoinSender {
  final PayjoinSender _sender;
  final PayjoinSessions _sessions;
  final PayjoinViewScope _view;

  const ViewScopedPayjoinSender(this._sender, this._sessions, this._view);

  @override
  Future<Result<PayjoinSenderSession, PayjoinFailure>> start(
    StartPayjoinSender request,
  ) async {
    final view = _view.capture();
    final refused = await _refuseHiddenWallet(view, request.walletId);
    if (refused != null) return Err(refused);
    final result = await _sender.start(request);
    return view.isCurrent ? result : const Err(_viewUnavailable);
  }

  @override
  Future<Result<PayjoinSession, PayjoinFailure>> broadcastOriginal(
    String sessionId, {
    BitcoinNetwork? network,
  }) async => switch (await _visibleById(
    _sessions,
    _view.capture(),
    sessionId,
    network: network,
  )) {
    Ok(value: null) => const Err(
      PayjoinSessionNotFoundFailure('Session not found'),
    ),
    Ok(value: final session?) => await _sender.broadcastOriginal(
      sessionId,
      network: session.network,
    ),
    Err(:final failure) => Err(failure),
  };

  @override
  Future<Result<PayjoinSession, PayjoinFailure>> retryProposal(
    String sessionId, {
    BitcoinNetwork? network,
  }) async => switch (await _visibleById(
    _sessions,
    _view.capture(),
    sessionId,
    network: network,
  )) {
    Ok(value: null) => const Err(
      PayjoinSessionNotFoundFailure('Session not found'),
    ),
    Ok(value: final session?) => await _sender.retryProposal(
      sessionId,
      network: session.network,
    ),
    Err(:final failure) => Err(failure),
  };

  @override
  Future<Result<bool, PayjoinFailure>> canBroadcastOriginal(
    String sessionId, {
    BitcoinNetwork? network,
  }) async => switch (await _visibleById(
    _sessions,
    _view.capture(),
    sessionId,
    network: network,
  )) {
    Ok(value: null) => const Ok(false),
    Ok(value: final session?) => await _sender.canBroadcastOriginal(
      sessionId,
      network: session.network,
    ),
    Err(:final failure) => Err(failure),
  };
}

/// The receiver role as the open view sees it. Settling only ever reaches the
/// receivers of wallets the view holds: a hidden receiver keeps running.
final class ViewScopedPayjoinReceiver implements PayjoinReceiver {
  final PayjoinReceiver _receiver;
  final PayjoinSessions _sessions;
  final PayjoinViewScope _view;

  const ViewScopedPayjoinReceiver(this._receiver, this._sessions, this._view);

  @override
  Future<Result<PayjoinReceiverSession, PayjoinFailure>> start(
    StartPayjoinReceiver request,
  ) async {
    final view = _view.capture();
    final refused = await _refuseHiddenWallet(view, request.walletId);
    if (refused != null) return Err(refused);
    final result = await _receiver.start(request);
    return view.isCurrent ? result : const Err(_viewUnavailable);
  }

  /// Cancelling an absent session is a no-op; a hidden one is left running,
  /// including one hidden by a view switch while the cancel waits.
  @override
  Future<Result<void, PayjoinFailure>> cancel(
    String sessionId, {
    BitcoinNetwork? network,
    PayjoinSettleAdmission? admit,
  }) async {
    final view = _view.capture();
    final PayjoinSession session;
    switch (await _visibleById(_sessions, view, sessionId, network: network)) {
      case Ok(value: final found?):
        session = found;
      case Ok():
        return const Ok(null);
      case Err(:final failure):
        return Err(failure);
    }
    final admission = _StillHeld(view, {session.walletId}, admit);
    final result = await _receiver.cancel(
      sessionId,
      network: session.network,
      admit: admission.call,
    );
    final failure = admission.failure;
    return failure == null ? result : Err(failure);
  }

  /// Settles the receivers the view held when called, each on its own
  /// network. A view switch stops it before the first receiver it no longer
  /// holds; otherwise the first failure is reported after trying them all.
  @override
  Future<Result<void, PayjoinFailure>> disableAll() async {
    final view = _view.capture();
    final List<PayjoinReceiverSession> receivers;
    switch (await _visibleReceivers(_sessions, view)) {
      case Ok(:final value):
        receivers = value;
      case Err(:final failure):
        return Err(failure);
    }
    final admission = _StillHeld(view, {
      for (final receiver in receivers) receiver.walletId,
    }, null);
    PayjoinFailure? first;
    for (final receiver in receivers) {
      if (admission.refused) break;
      if (await _receiver.cancel(
            receiver.id,
            network: receiver.network,
            admit: admission.call,
          )
          case Err(:final failure)) {
        first ??= failure;
      }
    }
    first ??= admission.failure;
    return first == null ? const Ok(null) : Err(first);
  }
}

/// Admits settling a receiver only while the view still holds the wallets it
/// held when the command began; the first refusal or unreadable membership
/// refuses every later one. The caller's own admission runs first, so the
/// membership read is the last thing awaited before the engine's effect.
final class _StillHeld {
  final PayjoinViewScope _view;
  final Set<String> _heldAtEntry;
  final PayjoinSettleAdmission? _caller;
  bool refused = false;
  PayjoinFailure? failure;

  _StillHeld(this._view, this._heldAtEntry, this._caller);

  Future<bool> call(String walletId) async {
    if (!refused && _heldAtEntry.contains(walletId)) {
      final caller = _caller;
      if (caller == null || await caller(walletId)) {
        switch (await _view.holdsWallet(walletId)) {
          case Ok(value: true):
            return true;
          case Ok():
            break;
          case Err(failure: final error):
            failure = error;
        }
      }
    }
    refused = true;
    return false;
  }
}

/// The policy as the open view uses it. The switches stay installation-wide,
/// but turning one off settles only the receivers of the view's wallets, and
/// a view switch during the sweep stops it.
final class ViewScopedPayjoinPolicy implements PayjoinPolicyAccess {
  final PayjoinPolicyAccess _policy;
  final PayjoinSessions _sessions;
  final PayjoinViewScope _view;

  const ViewScopedPayjoinPolicy(this._policy, this._sessions, this._view);

  @override
  Future<Result<PayjoinPolicy, PayjoinFailure>> load() => _policy.load();

  @override
  Stream<Result<PayjoinPolicy, PayjoinFailure>> watch() => _policy.watch();

  /// [settleWalletIds] is narrowed to the wallets the view holds.
  @override
  Future<Result<PayjoinPolicy, PayjoinFailure>> setActionEnabled(
    PayjoinAction action, {
    required bool enabled,
    Set<String>? settleWalletIds,
    PayjoinSettleAdmission? admitSettle,
  }) async {
    final view = _view.capture();
    final Set<String> held;
    switch (await _visibleReceivers(_sessions, view)) {
      case Ok(:final value):
        held = {
          for (final receiver in value)
            if (settleWalletIds == null ||
                settleWalletIds.contains(receiver.walletId))
              receiver.walletId,
        };
      case Err(:final failure):
        return Err(failure);
    }
    final admission = _StillHeld(view, held, admitSettle);
    final result = await _policy.setActionEnabled(
      action,
      enabled: enabled,
      settleWalletIds: held,
      admitSettle: admission.call,
    );
    final failure = admission.failure;
    return failure == null ? result : Err(failure);
  }

  @override
  Future<Result<PayjoinPolicy, PayjoinFailure>> setMinimumAmount(Sats amount) =>
      _policy.setMinimumAmount(amount);

  @override
  Future<Result<PayjoinPolicy, PayjoinFailure>> setSessionLifetime(
    Duration lifetime,
  ) => _policy.setSessionLifetime(lifetime);
}

/// The session reads as the open view sees them, reservations included.
/// Coin safety does not depend on them: Sync reads every session's
/// reservations through the unscoped role.
final class ViewScopedPayjoinSessions implements PayjoinSessions {
  final PayjoinSessions _sessions;
  final PayjoinViewScope _view;

  const ViewScopedPayjoinSessions(this._sessions, this._view);

  @override
  Future<PayjoinWalletHold> walletDeletionHold(Set<String> walletIds) async {
    final view = _view.capture();
    final visible = <String>{};
    for (final walletId in walletIds) {
      switch (await view.holdsWallet(walletId)) {
        case Ok(value: true):
          visible.add(walletId);
        case Ok(value: false):
          break;
        case Err():
          return PayjoinWalletHold.unknown;
      }
    }
    if (visible.isEmpty) return PayjoinWalletHold.none;
    final hold = await _sessions.walletDeletionHold(visible);
    return view.isCurrent ? hold : PayjoinWalletHold.unknown;
  }

  @override
  Future<Result<PayjoinSession?, PayjoinFailure>> byId(
    String sessionId, {
    BitcoinNetwork? network,
  }) => _visibleById(_sessions, _view.capture(), sessionId, network: network);

  @override
  Future<Result<List<PayjoinSession>, PayjoinFailure>> byTransactionId(
    String transactionId,
  ) async {
    final view = _view.capture();
    return switch (await _sessions.byTransactionId(transactionId)) {
      Ok(:final value) => await _visibleOf(view, value),
      Err(:final failure) => Err(failure),
    };
  }

  @override
  Future<Result<List<PayjoinSession>, PayjoinFailure>> list(
    PayjoinSessionFilter filter,
  ) async {
    final view = _view.capture();
    final walletId = filter.walletId;
    if (walletId != null) {
      switch (await view.holdsWallet(walletId)) {
        case Ok(value: false):
          return const Ok([]);
        case Err(:final failure):
          return Err(failure);
        case Ok():
          break;
      }
    }
    return switch (await _sessions.list(filter)) {
      Ok(:final value) => await _visibleOf(view, value),
      Err(:final failure) => Err(failure),
    };
  }

  /// Updates of hidden sessions are dropped; an unreadable membership is
  /// reported in their place.
  @override
  Stream<Result<PayjoinSession, PayjoinFailure>> watch({
    Set<String>? sessionIds,
    BitcoinNetwork? network,
  }) {
    final view = _view.capture();
    return _sessions
        .watch(sessionIds: sessionIds, network: network)
        .asyncMap<Result<PayjoinSession, PayjoinFailure>?>(
          (event) async => switch (event) {
            Ok(:final value) => switch (await view.holdsWallet(
              value.walletId,
            )) {
              Ok(value: true) => event,
              Ok(value: false) => null,
              Err(:final failure) => Err(failure),
            },
            Err() => event,
          },
        )
        .where((event) => event != null)
        .cast<Result<PayjoinSession, PayjoinFailure>>();
  }

  /// The outpoints held on [network] by sessions of the view's wallets.
  @override
  Future<Result<Set<Outpoint>, PayjoinFailure>> reservedOutpoints({
    required BitcoinNetwork network,
  }) async => switch (await inputReservations()) {
    Ok(:final value) => Ok({
      for (final reservation in value)
        if (reservation.network == network) reservation.outpoint,
    }),
    Err(:final failure) => Err(failure),
  };

  @override
  Future<Result<String?, PayjoinFailure>> visibleTransaction(
    String sessionId, {
    BitcoinNetwork? network,
  }) async => switch (await _visibleById(
    _sessions,
    _view.capture(),
    sessionId,
    network: network,
  )) {
    Ok(value: null) => const Ok(null),
    Ok(value: final session?) => await _sessions.visibleTransaction(
      sessionId,
      network: session.network,
    ),
    Err(:final failure) => Err(failure),
  };

  /// The reservations of the view's wallets only.
  @override
  Future<Result<List<PayjoinInputReservation>, PayjoinFailure>>
  inputReservations() async {
    final view = _view.capture();
    return switch (await _sessions.inputReservations()) {
      Ok(:final value) => await _visibleOf(
        view,
        value,
        walletOf: (reservation) => reservation.walletId,
      ),
      Err(:final failure) => Err(failure),
    };
  }
}
