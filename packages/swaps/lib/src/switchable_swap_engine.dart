import 'package:flutter/widgets.dart';

import 'dart:async';

import 'package:primitives/primitives.dart';

import 'data/boltz_swap_repository.dart';
import 'domain/boltz_swaps.dart';
import 'domain/entities/restored_swap.dart';
import 'domain/entities/swap.dart';
import 'domain/entities/swap_failure.dart';
import 'domain/entities/swap_master_key_info.dart';
import 'domain/swap_rescuer.dart';
import 'domain/swap_resolver.dart';
import 'domain/swap_candidates.dart';
import 'domain/swap_store.dart';
import 'domain/view_scoped_swap_store.dart';

/// One network's engine: its store and its Boltz provider.
typedef SwapEngineParts = ({SwapStore store, BoltzSwapRepository boltz});

/// The swap engine everything in the app holds. It forwards to the engine
/// for the current network and can [replace] it, so a network or server
/// switch reaches every holder without re-registering them.
class SwitchableSwapEngine
    implements SwapStore, SwapCandidates, SwapResolver, BoltzSwaps {
  SwapEngineParts _parts;
  final StreamController<Swap> _updates = StreamController<Swap>.broadcast();
  StreamSubscription<Swap>? _forwarding;
  bool _creationSuspended = false;
  bool _effectsSuspended = false;
  final Set<Future<void>> _creations = {};
  final Set<Future<void>> _effects = {};

  SwitchableSwapEngine(this._parts) {
    _forward();
  }

  SwapStore get _store => _parts.store;
  BoltzSwapRepository get _boltz => _parts.boltz;

  void suspendCreation() => _creationSuspended = true;

  void resumeCreation() => _creationSuspended = false;

  /// Completes when every claim, refund or other effect admitted so far has
  /// finished and handed its real result to its caller.
  Future<void> get effectsSettled async {
    while (_effects.isNotEmpty) {
      await Future.wait(_effects.toList());
    }
  }

  /// Runs a signing or publishing call. It is registered before its first
  /// await, and refused at once once effects are suspended, so a revocation can
  /// neither be overtaken nor confirmed while the call is running.
  Future<Result<T, SwapsFailure>> _effect<T>(
    Future<Result<T, SwapsFailure>> Function() run,
  ) {
    if (_effectsSuspended) {
      return Future.value(const Err(SwapsBusyFailure()));
    }
    final Future<Result<T, SwapsFailure>> running;
    try {
      running = run();
    } catch (error) {
      return Future.error(error);
    }
    late final Future<void> tracked;
    tracked = running
        .then<void>((_) {}, onError: (Object _) {})
        .whenComplete(() => _effects.remove(tracked));
    _effects.add(tracked);
    return running;
  }

  /// Completes when every creation admitted so far has finished.
  Future<void> get creationsSettled => Future.wait(_creations.toList());

  Future<Result<T, SwapsFailure>> _create<T>(
    Future<Result<T, SwapsFailure>> Function(BoltzSwapRepository) action,
  ) async {
    if (_creationSuspended) {
      return const Err(SwapsBusyFailure());
    }
    final completion = Completer<void>();
    _creations.add(completion.future);
    final provider = _boltz;
    try {
      return await action(provider);
    } finally {
      _creations.remove(completion.future);
      completion.complete();
    }
  }

  /// Points every call at [next] and closes the previous provider's
  /// connection. Calls already running on the previous engine finish there.
  Future<void> replace(SwapEngineParts next) async {
    final previous = _parts;
    if (identical(previous.boltz, next.boltz) &&
        identical(previous.store, next.store)) {
      return;
    }
    previous.boltz.suspendEffects();
    await previous.boltz.close();
    await _forwarding?.cancel();
    _parts = next;
    if (_effectsSuspended) next.boltz.suspendEffects();
    _forward();
  }

  Future<void> close() async {
    suspendCreation();
    suspendEffects();
    await _boltz.close();
    await Future.wait(_creations.toList());
    await _forwarding?.cancel();
    await _updates.close();
  }

  void _forward() {
    _forwarding = _boltz.updates.listen(
      _updates.add,
      onError: _updates.addError,
    );
  }

  // SwapStore

  @override
  Future<Result<Swap, SwapsFailure>> get(String swapId) => _store.get(swapId);

  @override
  Stream<Result<Swap, SwapsFailure>> watch(String swapId) =>
      _store.watch(swapId);

  @override
  Future<Result<List<Swap>, SwapsFailure>> all({String? walletId}) =>
      _store.all(walletId: walletId);

  @override
  Future<Result<Swap?, SwapsFailure>> byTxId(String txId) =>
      _store.byTxId(txId);

  @override
  Future<Result<List<Swap>, SwapsFailure>> ongoing({String? walletId}) =>
      _store.ongoing(walletId: walletId);

  // SwapCandidates

  SwapCandidates get _candidates => switch (_store) {
    final SwapCandidates candidates => candidates,
    _ => throw StateError('the swap store lists no candidates'),
  };

  @override
  Future<Result<List<Swap>, SwapsFailure>> candidatesById(String swapId) =>
      _candidates.candidatesById(swapId);

  @override
  Future<Result<List<Swap>, SwapsFailure>> candidatesByTxId(String txId) =>
      _candidates.candidatesByTxId(txId);

  @override
  Future<Result<Set<(String, String)>, SwapsFailure>> storedIdentities() =>
      _candidates.storedIdentities();

  @override
  Stream<void> changes(String swapId) => _candidates.changes(swapId);

  // SwapResolver

  @override
  NetworkEnv get environment => _boltz.environment;

  @override
  bool get isTestnet => _boltz.isTestnet;

  @override
  void suspendEffects() {
    _effectsSuspended = true;
    _boltz.suspendEffects();
  }

  @override
  void resumeEffects() {
    _effectsSuspended = false;
    _boltz.resumeEffects();
  }

  @override
  Future<Result<Swap, SwapsFailure>> resolve(
    Swap swap, {
    SwapViewFilter? view,
  }) => _effect(() => _boltz.resolve(swap, view: view));

  @override
  Future<Result<Swap, SwapsFailure>> resolveScriptPath(
    Swap swap, {
    SwapViewFilter? view,
  }) => _effect(() => _boltz.resolveScriptPath(swap, view: view));

  @override
  void listen(List<String> swapIds) => _boltz.listen(swapIds);

  @override
  Future<Result<void, SwapsFailure>> reconcile(List<String> swapIds) =>
      _boltz.reconcile(swapIds);

  @override
  Future<Result<void, SwapsFailure>> verifyCompletions({
    String? swapId,
    Network? network,
    RestoredSwap? funds,
  }) =>
      _boltz.verifyCompletions(swapId: swapId, network: network, funds: funds);

  @override
  Future<Result<Swap, SwapsFailure>> recordPendingLockup({
    required String swapId,
    required String signedTx,
    SwapViewFilter? view,
  }) => _boltz.recordPendingLockup(
    swapId: swapId,
    signedTx: signedTx,
    view: view,
  );

  @override
  Future<Result<void, SwapsFailure>> dropPendingLockup(
    String swapId, {
    SwapViewFilter? view,
  }) => _boltz.dropPendingLockup(swapId, view: view);

  @override
  Future<Result<Swap, SwapsFailure>> recordLockup({
    required String swapId,
    required String txid,
    int? lockupFeeSat,
    SwapViewFilter? view,
  }) => _boltz.recordLockup(
    swapId: swapId,
    txid: txid,
    lockupFeeSat: lockupFeeSat,
    view: view,
  );

  // BoltzSwaps

  @override
  Future<Result<(SwapLimits, SwapFees), SwapsFailure>> limitsAndFees(
    SwapType type,
  ) => _boltz.limitsAndFees(type);

  @override
  Future<Result<void, SwapsFailure>> checkServer() => _boltz.checkServer();

  @override
  Future<Result<LnSendSwap, SwapsFailure>> createBitcoinToLightningSwap({
    required String walletId,
    required String invoice,
    bool Function()? isCurrent,
  }) => _create(
    (provider) => provider.createBitcoinToLightningSwap(
      walletId: walletId,
      invoice: invoice,
      isCurrent: isCurrent,
    ),
  );

  @override
  Future<Result<LnSendSwap, SwapsFailure>> createLiquidToLightningSwap({
    required String walletId,
    required String invoice,
    bool Function()? isCurrent,
  }) => _create(
    (provider) => provider.createLiquidToLightningSwap(
      walletId: walletId,
      invoice: invoice,
      isCurrent: isCurrent,
    ),
  );

  @override
  Future<Result<LnReceiveSwap, SwapsFailure>> createLightningToBitcoinSwap({
    required String walletId,
    required int amountSat,
    String? description,
    bool Function()? isCurrent,
  }) => _create(
    (provider) => provider.createLightningToBitcoinSwap(
      walletId: walletId,
      amountSat: amountSat,
      description: description,
      isCurrent: isCurrent,
    ),
  );

  @override
  Future<Result<LnReceiveSwap, SwapsFailure>> createLightningToLiquidSwap({
    required String walletId,
    required int amountSat,
    String? description,
    bool Function()? isCurrent,
  }) => _create(
    (provider) => provider.createLightningToLiquidSwap(
      walletId: walletId,
      amountSat: amountSat,
      description: description,
      isCurrent: isCurrent,
    ),
  );

  @override
  Future<Result<ChainSwap, SwapsFailure>> createBitcoinToLiquidSwap({
    required String sendWalletId,
    required int amountSat,
    required ChainSwapDestination destination,
    bool Function()? isCurrent,
  }) => _create(
    (provider) => provider.createBitcoinToLiquidSwap(
      sendWalletId: sendWalletId,
      amountSat: amountSat,
      destination: destination,
      isCurrent: isCurrent,
    ),
  );

  @override
  Future<Result<ChainSwap, SwapsFailure>> createLiquidToBitcoinSwap({
    required String sendWalletId,
    required int amountSat,
    required ChainSwapDestination destination,
    bool Function()? isCurrent,
  }) => _create(
    (provider) => provider.createLiquidToBitcoinSwap(
      sendWalletId: sendWalletId,
      amountSat: amountSat,
      destination: destination,
      isCurrent: isCurrent,
    ),
  );

  @override
  Future<Result<SwapMasterKeyInfo?, SwapsFailure>> masterKeyInfo() =>
      _boltz.masterKeyInfo();

  @override
  Widget masterKeyView({
    required SwapMasterKeyInfo key,
    required TextStyle style,
    required Widget failure,
  }) => _boltz.masterKeyView(key: key, style: style, failure: failure);

  @override
  Future<Result<void, SwapsFailure>> deleteMasterKey(SwapMasterKeyInfo key) =>
      _boltz.deleteMasterKey(key);
}

/// Live provider updates used by the package's watcher.
extension SwitchableSwapUpdates on SwitchableSwapEngine {
  Stream<Swap> get providerUpdates => _updates.stream;
}

/// Recovery is supplied only to the package's view-scoped commands.
extension SwitchableSwapRecovery on SwitchableSwapEngine {
  SwapRescuer get recovery => _EngineSwapRecovery(this);
}

final class _EngineSwapRecovery implements SwapRescuer {
  final SwitchableSwapEngine _engine;

  const _EngineSwapRecovery(this._engine);

  @override
  Future<Result<List<RestoredSwap>, SwapsFailure>> restore({
    SwapViewFilter? view,
  }) => _engine._boltz.restore(view: view);

  @override
  Future<Result<RescueLockupAmounts, SwapsFailure>> rescueLockupAmounts(
    RestoredSwap restored, {
    required SwapViewFilter view,
  }) => _engine._boltz.rescueLockupAmounts(restored, view: view);

  @override
  Future<Result<Swap?, SwapsFailure>> rescue(
    RestoredSwap restored, {
    required String walletId,
    required WalletHolding holds,
    required RescueConfirmation confirm,
    int? confirmedLockupSat,
  }) => _engine._effect(
    () => _engine._boltz.rescue(
      restored,
      walletId: walletId,
      holds: holds,
      confirm: confirm,
      confirmedLockupSat: confirmedLockupSat,
    ),
  );
}
