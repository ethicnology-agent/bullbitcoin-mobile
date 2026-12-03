import 'package:primitives/primitives.dart';
import 'package:swaps/src/domain/entities/restored_swap.dart';
import 'package:swaps/src/domain/entities/swap.dart';
import 'package:swaps/src/domain/entities/swap_failure.dart';

/// Drives one provider's swaps to resolution. Every provider implements
/// it; the [SwapWatcher] needs nothing else.
abstract interface class SwapResolver {
  NetworkEnv get environment;
  bool get isTestnet;

  /// Revoke new effects while retaining already-admitted work and receipts.
  void suspendEffects();

  /// Only the drained, current lifecycle owner may resume effects.
  void resumeEffects();

  /// Swaps the provider changed, as it reports them.
  Stream<Swap> get updates;

  /// Settles a lockup whose broadcast is being confirmed, then performs
  /// [Swap.nextAction]: claim, refund or the cooperative signature. Returns
  /// the swap as stored afterwards.
  Future<Result<Swap, SwapsFailure>> resolve(Swap swap);

  /// [resolve] on the script path only, without the provider: the way out
  /// when the provider is unreachable or will not cooperate.
  Future<Result<Swap, SwapsFailure>> resolveScriptPath(Swap swap);

  /// Subscribes [swapIds] to live provider events.
  void listen(List<String> swapIds);

  /// Pulls each swap's current provider status through the same pipeline
  /// as live events: recovery never depends on event replay.
  Future<Result<void, SwapsFailure>> reconcile(List<String> swapIds);

  /// Reopens swaps recorded as resolved without proof on chain: every stored
  /// swap, or only the one of [swapId] (on [network] when given). [funds] is
  /// the provider's restore verdict for that swap: when it still holds funds
  /// a terminal row cannot account for, the row is reopened (status only,
  /// wallets kept) so its claim or refund starts.
  Future<Result<void, SwapsFailure>> verifyCompletions({
    String? swapId,
    Network? network,
    RestoredSwap? funds,
  });

  /// Stores our signed lockup before it is broadcast. Refuses a swap that
  /// already records a lockup or holds a different one being confirmed.
  Future<Result<Swap, SwapsFailure>> recordPendingLockup({
    required String swapId,
    required String signedTx,
  });

  /// Forgets a stored lockup the node refused or that was never sent.
  Future<Result<void, SwapsFailure>> dropPendingLockup(String swapId);

  /// Records our broadcast lockup [txid]. The first recorded lockup is kept.
  Future<Result<Swap, SwapsFailure>> recordLockup({
    required String swapId,
    required String txid,
    int? lockupFeeSat,
  });

  /// Swaps recoverable from the provider with our rescue key.
  Future<Result<List<RestoredSwap>, SwapsFailure>> restore();

  /// Stores a restored swap so it is driven again; funds land in
  /// [walletId] on the swap's acting chain. A swap already stored here is
  /// left exactly as it is, whichever wallet view holds it, and returned for
  /// the watcher to re-evaluate. Null when the stored row cannot be read.
  ///
  /// [holds] authorizes every wallet the rescue names: the selected one and,
  /// for a chain claim, the counterpart it picks, chosen only among wallets
  /// [holds] accepts; none there refuses the rescue. [confirm] is asked again,
  /// under the swap's lock right before anything is written, whether those
  /// wallets are still held in the same session; any change refuses it.
  Future<Result<Swap?, SwapsFailure>> rescue(
    RestoredSwap restored, {
    required String walletId,
    required WalletHolding holds,
    required RescueConfirmation confirm,
  });
}

/// Whether the session that started a rescue is still open and holds every
/// wallet in the set; an [Err] is a failure, never a no.
typedef RescueConfirmation = Future<Result<bool, SwapsFailure>> Function(
  Set<String> walletIds,
);

/// Whether the caller may use a wallet; an [Err] is a failure, never a no.
typedef WalletHolding = Future<Result<bool, SwapsFailure>> Function(
  String walletId,
);
