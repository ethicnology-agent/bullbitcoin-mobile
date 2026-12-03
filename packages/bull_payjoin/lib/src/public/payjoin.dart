import 'package:bull_payjoin/src/domain/payjoin_failure.dart';
import 'package:bull_payjoin/src/domain/payjoin_policy.dart';
import 'package:bull_payjoin/src/domain/payjoin_requests.dart';
import 'package:bull_payjoin/src/domain/payjoin_session.dart';
import 'package:bull_payjoin/src/domain/payjoin_view_scope.dart';
import 'package:bull_payjoin/src/public/payjoin_roles.dart';
import 'package:bull_payjoin/src/public/view_scoped_payjoin.dart';
import 'package:primitives/primitives.dart';

final class Payjoin {
  final PayjoinSender sender;
  final PayjoinReceiver receiver;
  final PayjoinSessions sessions;
  final PayjoinPolicyAccess policy;
  final PayjoinDiagnostics diagnostics;

  const Payjoin({
    required this.sender,
    required this.receiver,
    required this.sessions,
    required this.policy,
    required this.diagnostics,
  });

  factory Payjoin.unavailable(PayjoinFailure failure) => Payjoin(
    sender: _UnavailablePayjoinSender(failure),
    receiver: _UnavailablePayjoinReceiver(failure),
    sessions: _UnavailablePayjoinSessions(failure),
    policy: _UnavailablePayjoinPolicy(failure),
    diagnostics: _UnavailablePayjoinDiagnostics(failure),
  );

  /// This capability as the open [view] sees it: a session, and the inputs
  /// it reserves, are visible and usable only while the view holds its wallet,
  /// and a hidden one answers as an absent one. Disabling receivers settles
  /// only the view's own. Only the roles change: the engine keeps polling,
  /// resuming and recovering every session, the policy switches and
  /// diagnostics stay installation-wide, and coin safety must read the
  /// reservations through this unscoped capability.
  Payjoin scopedTo(PayjoinViewScope view) => Payjoin(
    sender: ViewScopedPayjoinSender(sender, sessions, view),
    receiver: ViewScopedPayjoinReceiver(receiver, sessions, view),
    sessions: ViewScopedPayjoinSessions(sessions, view),
    policy: ViewScopedPayjoinPolicy(policy, sessions, view),
    diagnostics: diagnostics,
  );
}

final class _UnavailablePayjoinSender implements PayjoinSender {
  final PayjoinFailure _failure;

  const _UnavailablePayjoinSender(this._failure);

  @override
  Future<Result<PayjoinSession, PayjoinFailure>> retryProposal(
    String sessionId, {
    BitcoinNetwork? network,
  }) async => Err(_failure);

  @override
  Future<Result<PayjoinSession, PayjoinFailure>> broadcastOriginal(
    String sessionId, {
    BitcoinNetwork? network,
  }) async => Err(_failure);

  @override
  Future<Result<bool, PayjoinFailure>> canBroadcastOriginal(
    String sessionId, {
    BitcoinNetwork? network,
  }) async => Err(_failure);

  @override
  Future<Result<PayjoinSenderSession, PayjoinFailure>> start(
    StartPayjoinSender request,
  ) async => Err(_failure);
}

final class _UnavailablePayjoinReceiver implements PayjoinReceiver {
  final PayjoinFailure _failure;

  const _UnavailablePayjoinReceiver(this._failure);

  @override
  Future<Result<void, PayjoinFailure>> cancel(
    String sessionId, {
    BitcoinNetwork? network,
    PayjoinSettleAdmission? admit,
  }) async => Err(_failure);

  @override
  Future<Result<void, PayjoinFailure>> disableAll() async => Err(_failure);

  @override
  Future<Result<PayjoinReceiverSession, PayjoinFailure>> start(
    StartPayjoinReceiver request,
  ) async => Err(_failure);
}

final class _UnavailablePayjoinSessions implements PayjoinSessions {
  final PayjoinFailure _failure;

  const _UnavailablePayjoinSessions(this._failure);

  @override
  Future<PayjoinWalletHold> walletDeletionHold(Set<String> walletIds) async =>
      walletIds.isEmpty ? PayjoinWalletHold.none : PayjoinWalletHold.unknown;

  @override
  Future<Result<PayjoinSession?, PayjoinFailure>> byId(
    String sessionId, {
    BitcoinNetwork? network,
  }) async => Err(_failure);

  @override
  Future<Result<List<PayjoinSession>, PayjoinFailure>> byTransactionId(
    String transactionId,
  ) async => Err(_failure);

  @override
  Future<Result<List<PayjoinSession>, PayjoinFailure>> list(
    PayjoinSessionFilter filter,
  ) async => Err(_failure);

  @override
  Future<Result<Set<Outpoint>, PayjoinFailure>> reservedOutpoints({
    required BitcoinNetwork network,
  }) async => Err(_failure);

  @override
  Future<Result<List<PayjoinInputReservation>, PayjoinFailure>>
  inputReservations() async => Err(_failure);

  @override
  Stream<Result<PayjoinSession, PayjoinFailure>> watch({
    Set<String>? sessionIds,
    BitcoinNetwork? network,
  }) => Stream.value(Err(_failure));

  @override
  Future<Result<String?, PayjoinFailure>> visibleTransaction(
    String sessionId, {
    BitcoinNetwork? network,
  }) async => Err(_failure);
}

final class _UnavailablePayjoinPolicy implements PayjoinPolicyAccess {
  final PayjoinFailure _failure;

  const _UnavailablePayjoinPolicy(this._failure);

  @override
  Future<Result<PayjoinPolicy, PayjoinFailure>> load() async => Err(_failure);

  @override
  Future<Result<PayjoinPolicy, PayjoinFailure>> setActionEnabled(
    PayjoinAction action, {
    required bool enabled,
    Set<String>? settleWalletIds,
    PayjoinSettleAdmission? admitSettle,
  }) async => Err(_failure);

  @override
  Future<Result<PayjoinPolicy, PayjoinFailure>> setMinimumAmount(
    Sats amount,
  ) async => Err(_failure);

  @override
  Future<Result<PayjoinPolicy, PayjoinFailure>> setSessionLifetime(
    Duration lifetime,
  ) async => Err(_failure);

  @override
  Stream<Result<PayjoinPolicy, PayjoinFailure>> watch() =>
      Stream.value(Err(_failure));
}

final class _UnavailablePayjoinDiagnostics implements PayjoinDiagnostics {
  final PayjoinFailure _failure;

  const _UnavailablePayjoinDiagnostics(this._failure);

  @override
  Future<Result<PayjoinRelayHealth, PayjoinFailure>> relayHealth() async =>
      Err(_failure);
}
