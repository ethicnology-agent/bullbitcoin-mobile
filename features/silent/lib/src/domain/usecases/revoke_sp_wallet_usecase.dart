import 'package:bull_logger/bull_logger.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/ports/sp_account_files_port.dart';
import 'package:silent/src/domain/repositories/sp_account_repository.dart';
import 'package:silent/src/domain/repositories/sp_backend_config_repository.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/sp_session_guard.dart';
import 'package:silent/src/domain/entities/sp_instance.dart';
import 'package:silent/src/domain/usecases/resolve_sp_instance_usecase.dart';

class RevokeSpWalletUsecase {
  final SpAccountRepository _repository;
  final SpAccountFilesPort _files;
  final SpBackendConfigRepository _configRepository;
  final ResolveSpInstanceUsecase _instances;
  final SpSessionGuard _guard;

  RevokeSpWalletUsecase({
    required this._repository,
    required this._files,
    required this._configRepository,
    required this._instances,
    required this._guard,
  });

  /// Revoke the SP wallet.
  ///
  /// The order matters and is the reason this lives in a use case rather than
  /// behind one repository call:
  ///   1. Write the `.revoked` sentinel BEFORE any teardown, so a self-heal
  ///      racing the teardown sees a revoked dir and refuses to reload it.
  ///   2. Dispose the live session so the sqlite handle is released before the
  ///      delete. A dispose timeout must NOT abort the revoke (that would leave
  ///      the wallet undeletable), so it is logged and the revoke proceeds.
  ///   3. Delete the backups first, then the account dir. Sweeping backups
  ///      first means a failure here still leaves the dir and its sentinel in
  ///      place, so the wallet stays unloadable and a retry is safe. Deleting
  ///      the dir first would strand a backup with no sentinel anywhere, which
  ///      the next session establish would adopt as a live wallet.
  ///   4. Delete the persisted backend config so the wallet cannot be
  ///      reconstructed. A delete failure must not abort the revoke.
  ///   5. Emit `SilentSetupChanged` so observers (the wallet home) re-evaluate and
  ///      drop the SP card.
  ///
  /// The whole flow runs under `beginTeardown`/`endTeardown` so a live cubit's
  /// self-heal cannot establish a competing session mid-revoke, and under
  /// [SpSessionGuard] so a backend-config save rebuilding that same session
  /// cannot interleave with it.
  ///
  /// Idempotent: safe to re-run when already revoked or the dir is already gone.
  ///
  /// Only an instance the active view owns is destroyed. Otherwise the revoke
  /// succeeds as it does when nothing is set up and leaves every file in place:
  /// a view never destroys an instance it cannot prove is its own.
  ///
  /// Returns `Err` when the on-disk delete failed; the `.revoked` sentinel is
  /// already written and observers already dropped the SP card, so the caller
  /// only needs to surface a retry prompt.
  Future<Result<void, SilentFailure>> execute() {
    // The view that asked, captured before waiting for the guard: a view
    // change during the wait must not let the next view's rights run it.
    final generation = _configRepository.setUpGeneration;
    return _guard.exclusive(() => _revoke(generation));
  }

  Future<Result<void, SilentFailure>> _revoke(int generation) async {
    if (_configRepository.setUpGeneration != generation) {
      return const Err(SilentUnexpected('SP revoke failed'));
    }
    final Fingerprint owner;
    switch (await _instances.execute()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: SpInstanceOwned(owner: final owned)):
        owner = owned;
      case Ok(value: SpInstanceAbsent()):
        // Nothing this view owns is set up. Files left without a readable
        // owner are not provably this view's to destroy, so they stay.
        _configRepository.setIsSetUpNow(isSetUp: false);
        return const Ok(null);
      case Ok(value: SpInstanceHidden()):
        return const Ok(null);
    }
    // Resolving the instance awaited: the view must still be the one that
    // asked before anything is torn down.
    if (_configRepository.setUpGeneration != generation) {
      return const Err(SilentUnexpected('SP revoke failed'));
    }
    // The durable proof comes first: until the record is deleted it says the
    // instance is revoked, whatever happens to the files below.
    if (await _configRepository.markRevoked() case Err(:final failure)) {
      return Err(failure);
    }
    _repository.beginTeardown();
    try {
      final revoked = await _revokeOnDisk(owner);
      // The sentinel is on disk now, so the wallet is unloadable even if the
      // delete failed.
      _configRepository.setIsSetUpNow(isSetUp: false);
      if (revoked case Err(:final failure)) return Err(failure);

      if (await _configRepository.delete() case Err(:final failure)) {
        log.warning(
          'RevokeSpWalletUsecase: config delete failed, proceeding: '
          '${failure.logMessage}',
        );
      }

      _repository.notifySetupChanged();
      return const Ok(null);
    } catch (e) {
      return Err(SilentUnexpected('SP revoke failed: $e'));
    } finally {
      _repository.endTeardown();
    }
  }

  Future<Result<void, SilentFailure>> _revokeOnDisk(Fingerprint owner) async {
    final bool accountDirExists;
    switch (await _files.accountDirExists()) {
      case Ok(:final value):
        accountDirExists = value;
      case Err(:final failure):
        return Err(failure);
    }

    if (accountDirExists) {
      if (await _files.writeRevokedSentinel() case Err(:final failure)) {
        log.severe(
          message: 'Failed to write SP revoke sentinel',
          error: failure,
          trace: StackTrace.current,
        );
        return Err(failure);
      }
    }

    if (_repository.hasSession) {
      if (await _repository.dispose() case Err(:final failure)) {
        log.warning(
          'RevokeSpWalletUsecase: dispose failed, proceeding: '
          '${failure.logMessage}',
        );
      }
    }

    if (await _files.deleteOrphanBackups(owner: owner) case Err(
      :final failure,
    )) {
      return _afterFailedDelete(failure);
    }
    if (await _files.deleteAccountDir() case Err(:final failure)) {
      return _afterFailedDelete(failure);
    }
    return const Ok(null);
  }

  /// The account dir is still (partly) on disk. Put the sentinel back, since
  /// the delete may have removed it before failing on a locked child, and tell
  /// observers to drop the SP card before reporting the failure.
  Future<Result<void, SilentFailure>> _afterFailedDelete(
    SilentFailure failure,
  ) async {
    log.severe(
      message:
          'Failed to delete SP account directory; sentinel left in place so '
          'wallet will not be loaded',
      error: failure,
      trace: StackTrace.current,
    );
    if (await _files.accountDirExists() case Ok(value: true)) {
      if (await _files.writeRevokedSentinel(skipIfPresent: true) case Err(
        failure: final sentinelFailure,
      )) {
        log.severe(
          message:
              'Failed to re-create SP revoke sentinel after delete failure; '
              'on-disk wallet may still be reloadable',
          error: sentinelFailure,
          trace: StackTrace.current,
        );
      }
    }
    _repository.notifySetupChanged();
    return Err(failure);
  }
}
