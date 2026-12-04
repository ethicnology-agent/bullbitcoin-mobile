import 'package:bull_payjoin/src/domain/payjoin_failure.dart';
import 'package:bull_payjoin/src/domain/payjoin_policy.dart';
import 'package:bull_payjoin/src/domain/payjoin_requests.dart';
import 'package:bull_payjoin/src/domain/payjoin_session.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

/// A command naming a session by id may also pass its [BitcoinNetwork]: an id
/// is only unique within its network, and without one an id that names
/// sessions on several networks is refused.
abstract interface class PayjoinSender {
  /// Retry the same retained proposal; never creates another payment.
  @useResult
  Future<Result<PayjoinSession, PayjoinFailure>> retryProposal(
    String sessionId, {
    BitcoinNetwork? network,
  });

  @useResult
  Future<Result<PayjoinSenderSession, PayjoinFailure>> start(
    StartPayjoinSender request,
  );

  @useResult
  Future<Result<PayjoinSession, PayjoinFailure>> broadcastOriginal(
    String sessionId, {
    BitcoinNetwork? network,
  });

  @useResult
  Future<Result<bool, PayjoinFailure>> canBroadcastOriginal(
    String sessionId, {
    BitcoinNetwork? network,
  });
}

abstract interface class PayjoinReceiver {
  @useResult
  Future<Result<PayjoinReceiverSession, PayjoinFailure>> start(
    StartPayjoinReceiver request,
  );

  /// [admit] is asked just before the session is settled; `false` leaves it.
  @useResult
  Future<Result<void, PayjoinFailure>> cancel(
    String sessionId, {
    BitcoinNetwork? network,
    PayjoinSettleAdmission? admit,
  });

  @useResult
  Future<Result<void, PayjoinFailure>> disableAll();
}

/// Whether Payjoin still needs any of the supplied wallets.
enum PayjoinWalletHold { none, held, unknown }

abstract interface class PayjoinSessions {
  /// Checks recovery dependencies only for the supplied wallet IDs. Callers
  /// deciding a view-visible outcome must pass IDs authorized in that view.
  Future<PayjoinWalletHold> walletDeletionHold(Set<String> walletIds);
  @useResult
  Future<Result<PayjoinSession?, PayjoinFailure>> byId(
    String sessionId, {
    BitcoinNetwork? network,
  });

  @useResult
  Future<Result<List<PayjoinSession>, PayjoinFailure>> byTransactionId(
    String transactionId,
  );

  @useResult
  Future<Result<List<PayjoinSession>, PayjoinFailure>> list(
    PayjoinSessionFilter filter,
  );

  /// Session updates, optionally narrowed to [sessionIds] and to one
  /// [network]. An id is only unique within its network, so a caller holding
  /// an id must also pass its network to avoid hearing another network's
  /// session of the same id.
  Stream<Result<PayjoinSession, PayjoinFailure>> watch({
    Set<String>? sessionIds,
    BitcoinNetwork? network,
  });

  /// The outpoints [network]'s unfinished sessions hold, and only those: a
  /// txid/vout is an identity per chain, so another network's session must
  /// never freeze this network's coin selection.
  @useResult
  Future<Result<Set<Outpoint>, PayjoinFailure>> reservedOutpoints({
    required BitcoinNetwork network,
  });

  /// The session's transaction the network already knows (its original or
  /// its payjoin transaction, after a fresh lookup), or null when neither is
  /// visible. An expired session carries no broadcast outcome; this is how
  /// a caller tells "nothing went out" from "the fallback went out and its
  /// bookkeeping did not" before offering the payment again.
  @useResult
  Future<Result<String?, PayjoinFailure>> visibleTransaction(
    String sessionId, {
    BitcoinNetwork? network,
  });

  /// Every input an unfinished session holds, with its owning session. A
  /// failed read is an error, never an empty list.
  @useResult
  Future<Result<List<PayjoinInputReservation>, PayjoinFailure>>
  inputReservations();
}

abstract interface class PayjoinPolicyAccess {
  @useResult
  Future<Result<PayjoinPolicy, PayjoinFailure>> load();

  Stream<Result<PayjoinPolicy, PayjoinFailure>> watch();

  /// Turning off receive or buy settles the receivers it no longer permits:
  /// every one, or with [settleWalletIds] only those of these wallets. A
  /// refusal of [admitSettle], asked just before each one, ends the sweep.
  @useResult
  Future<Result<PayjoinPolicy, PayjoinFailure>> setActionEnabled(
    PayjoinAction action, {
    required bool enabled,
    Set<String>? settleWalletIds,
    PayjoinSettleAdmission? admitSettle,
  });

  @useResult
  Future<Result<PayjoinPolicy, PayjoinFailure>> setMinimumAmount(Sats amount);

  @useResult
  Future<Result<PayjoinPolicy, PayjoinFailure>> setSessionLifetime(
    Duration lifetime,
  );
}

abstract interface class PayjoinDiagnostics {
  @useResult
  Future<Result<PayjoinRelayHealth, PayjoinFailure>> relayHealth();
}
