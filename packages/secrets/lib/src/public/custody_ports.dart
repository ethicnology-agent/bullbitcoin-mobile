import 'package:primitives/primitives.dart';

/// Whether something outside Secrets still needs a wallet or a seed. Only
/// [none] lets a deferred deletion proceed.
enum CustodyHold {
  /// Nothing depends on it.
  none,

  /// Something does: keep it.
  held,

  /// The dependency could not be established: keep it.
  unknown,
}

/// Installation-wide dependencies of a wallet or a seed that Secrets cannot
/// see: non-terminal swaps, active payjoin sessions, Ark funds, claims and
/// exits, a Silent Payments instance, pending exchange orders. Asked only
/// before a physical deletion, never to decide a visible outcome.
abstract interface class CustodyDependencies {
  Future<CustodyHold> wallet(String walletId, NetworkEnv network);
  Future<CustodyHold> seed(Fingerprint seed);
}

/// The conservative default until each feature answers for itself: nothing is
/// known, so nothing is physically deleted.
final class UnwiredCustodyDependencies implements CustodyDependencies {
  const UnwiredCustodyDependencies();

  @override
  Future<CustodyHold> wallet(String walletId, NetworkEnv network) async =>
      CustodyHold.unknown;

  @override
  Future<CustodyHold> seed(Fingerprint seed) async => CustodyHold.unknown;
}

/// The owner of native wallet stores, which deletes one once no view holds
/// its wallet. [stillReleased] is asked again under the store's own writer
/// lock; a false answer keeps the store. The store's identity is its wallet
/// id and the network code Secrets recorded.
abstract interface class NativeStoreRelease {
  Future<Result<void, Failure>> release(
    String walletId,
    String network, {
    required Future<bool> Function() stillReleased,
  });
}

/// Records that decorate a wallet, deleted once its native store is: a
/// failure leaves an orphan record and never restores the wallet.
abstract interface class ReleasedWalletCleanup {
  Future<Result<void, Failure>> walletReleased(String walletId);
}

/// Checks ongoing dependencies involving a departing wallet and visible
/// through the view's complete wallet membership.
typedef ViewWalletDependencies = Future<CustodyHold> Function(
  Set<String> visibleWalletIds,
  Set<String> departingWalletIds,
);
