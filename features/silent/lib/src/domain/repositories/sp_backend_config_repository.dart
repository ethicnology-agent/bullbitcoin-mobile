import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/entities/sp_backend_config.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:meta/meta.dart';

/// The stored configuration with the seed that owns the instance. [owner] is
/// null for an instance created before owners were recorded; [revoked] marks
/// an instance whose revoke has started and must never be reopened.
typedef SpStoredBackend = ({
  SpBackendConfig config,
  Fingerprint? owner,
  bool revoked,
});

/// Persists the [SpBackendConfig] so the live session can be reconstructed via
/// `createFromSecret` on every load, instead of relying on `SpAccount.load`
/// reading a config file the FFI create path never writes.
abstract interface class SpBackendConfigRepository {
  /// Synchronous view of "the SP wallet is set up", for the GoRouter redirect
  /// that gates SP routes and cannot await.
  ///
  /// `CheckSpWalletSetupUsecase` stays the authority; this is the cached view
  /// of its last answer, refreshed on every check and written directly by
  /// create and revoke so a redirect in the same turn as the navigation that
  /// follows already sees the new value. Kept here rather than in a separate
  /// holder so one object owns the value.
  bool get isSetUpNow;

  /// Update the cached view. Called by the setup check, create, and revoke.
  void setIsSetUpNow({required bool isSetUp});

  /// Changes whenever [invalidateSetUpNow] runs. A setup check publishes its
  /// answer only while the generation it started under is still current, so a
  /// read authorized for one view never lands in the cache under the next.
  int get setUpGeneration;

  /// Clear the cached view and start a new generation, on a view change.
  void invalidateSetUpNow();

  /// Persist the config, keeping the owner already stored with it. This is a
  /// try/catch boundary; a storage write failure is `Err`, never a throw.
  @useResult
  Future<Result<void, SilentFailure>> save(SpBackendConfig config);

  /// Persist the config of a new instance together with its [owner].
  @useResult
  Future<Result<void, SilentFailure>> saveOwned(
    SpBackendConfig config,
    Fingerprint owner,
  );

  /// Record [owner] on the stored instance only while it still has none and
  /// [stillProvable] holds, checked inside the write. `Ok(false)` when nothing
  /// was written because the instance is gone, already owned, or its owner is
  /// no longer provable; the caller reads it again. Serialized with every
  /// other write, so a concurrent delete is never undone.
  @useResult
  Future<Result<bool, SilentFailure>> claim(
    Fingerprint owner, {
    required Future<bool> Function() stillProvable,
  });

  /// Mark the stored instance revoked, keeping its config and owner, before
  /// any of its files is touched. `Ok(false)` when nothing is stored.
  @useResult
  Future<Result<bool, SilentFailure>> markRevoked();

  /// Read the stored config and its owner, with the same outcomes as [fetch].
  @useResult
  Future<Result<SpStoredBackend?, SilentFailure>> fetchStored();

  /// Read the stored config. `Ok(null)` when nothing is stored; `Err` with
  /// [SilentConfigInvalid] when the stored JSON is corrupt or names an unknown
  /// network, or [SilentUnexpected] when the storage read itself failed (a locked
  /// keystore). This is a try/catch boundary; callers never see a raw
  /// exception.
  @useResult
  Future<Result<SpBackendConfig?, SilentFailure>> fetch();

  /// Drop the stored config. This is a try/catch boundary; a storage delete
  /// failure is `Err`, never a throw.
  @useResult
  Future<Result<void, SilentFailure>> delete();
}

extension SpBackendConfigRepositoryX on SpBackendConfigRepository {
  /// The stored config, treating a corrupt or unknown-network config as absent:
  /// `Ok(null)` for both "nothing stored" and [SilentConfigInvalid], since setup
  /// overwrites a corrupt config anyway.
  ///
  /// A storage read failure stays `Err`. A keystore that cannot be read is not
  /// the same as "no wallet", and folding it to null lets a second setup run
  /// over a live one.
  @useResult
  Future<Result<SpBackendConfig?, SilentFailure>> fetchOrNull() async =>
      switch (await fetch()) {
        Ok(:final value) => Ok(value),
        Err(failure: SilentConfigInvalid()) => const Ok(null),
        Err(:final failure) => Err(failure),
      };
}
