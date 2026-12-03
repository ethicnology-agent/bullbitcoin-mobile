import 'package:primitives/primitives.dart'
    show Err, Failure, Fingerprint, NetworkEnv, Ok, Result;
import 'package:secrets/secrets.dart' show SeedReferencePort;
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
  Future<CustodyHold> wallet(String walletId, NetworkEnv network) async =>
      CustodyHold.none;

  @override
  Future<CustodyHold> seed(Fingerprint seed) async => CustodyHold.none;
}

/// Native-store failure scripted by a test.
final class NativeUnavailable extends Failure {
  const NativeUnavailable() : super('native unavailable');
}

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
