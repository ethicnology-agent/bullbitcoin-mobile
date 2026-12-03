import 'package:primitives/primitives.dart'
    show Err, Failure, Fingerprint, Ok, Result;
import 'package:secrets/secrets.dart' show SeedReferencePort;
import 'package:swaps/swaps.dart' show Swap, SwapStore, SwapsFailure;
import 'package:secrets/custody.dart'
    show CustodyDependencies, CustodyHold, NativeStoreRelease;

/// Native stores that are never touched. Releases are recorded so a test can
/// prove which deletions the custody coordinator carried out, and their
/// outcome is scripted per call.
final class FakeNativeStores implements NativeStoreRelease {
  final List<({String id, String network})> released = [];

  /// Runs before the coordinator's own check under the writer lock.
  Future<void> Function()? beforeRelease;

  Result<void, Failure> Function(String id)? releaseOutcome;

  @override
  Future<Result<void, Failure>> release(
    String walletId,
    String network, {
    required Future<bool> Function() stillReleased,
  }) async {
    await beforeRelease?.call();
    if (!await stillReleased()) return const Err(_Held());
    final outcome = releaseOutcome?.call(walletId) ?? const Ok(null);
    if (outcome is Ok) released.add((id: walletId, network: network));
    return outcome;
  }
}

final class _Held extends Failure {
  const _Held() : super('held again');
}

/// Nothing outside the inventory depends on any wallet or seed.
final class NoCustodyDependencies implements CustodyDependencies {
  const NoCustodyDependencies();

  @override
  Future<CustodyHold> wallet(String walletId) async => CustodyHold.none;

  @override
  Future<CustodyHold> seed(Fingerprint seed) async => CustodyHold.none;
}

/// Native-store failure scripted by a test.
final class NativeUnavailable extends Failure {
  const NativeUnavailable() : super('native unavailable');
}

/// A swap store holding no swaps, or an outcome the test scripts.
final class FakeSwapStore implements SwapStore {
  FakeSwapStore({this.ongoingOutcome = const Ok<List<Swap>, SwapsFailure>([])});

  Result<List<Swap>, SwapsFailure> ongoingOutcome;
  final List<String?> ongoingQueries = [];

  /// Runs once the swap check is reached, before the inventory removal.
  void Function()? onOngoing;

  @override
  Future<Result<List<Swap>, SwapsFailure>> ongoing({String? walletId}) async {
    ongoingQueries.add(walletId);
    onOngoing?.call();
    return ongoingOutcome;
  }

  @override
  Future<Result<Swap, SwapsFailure>> get(String swapId) =>
      throw UnimplementedError('get is not part of wallet deletion');

  @override
  Stream<Swap> watch(String swapId) =>
      throw UnimplementedError('watch is not part of wallet deletion');

  @override
  Future<Result<List<Swap>, SwapsFailure>> all({String? walletId}) =>
      throw UnimplementedError('all is not part of wallet deletion');

  @override
  Future<Result<Swap?, SwapsFailure>> byTxId(String txId) =>
      throw UnimplementedError('byTxId is not part of wallet deletion');
}

/// A custody owner counted besides the wallet inventory. Its outcome is a
/// callback so a test can script references, an incomplete read or a throw.
final class FakeSeedOwner implements SeedReferencePort {
  FakeSeedOwner(this.outcome);

  final Future<Result<Set<Fingerprint>, Failure>> Function() outcome;
  int reads = 0;

  @override
  Future<Result<Set<Fingerprint>, Failure>> getCustodyFingerprints() {
    reads++;
    return outcome();
  }
}
