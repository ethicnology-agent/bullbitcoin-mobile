import '../sp_config.dart';

import 'package:preferences/preferences.dart';
import 'package:silent/src/domain/ports/sp_account_files_port.dart';
import 'package:silent/src/domain/repositories/sp_account_repository.dart';
import 'package:silent/src/domain/repositories/sp_backend_config_repository.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/entities/sp_backend_config.dart';
import 'package:silent/src/domain/entities/sp_instance.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/sp_session_guard.dart';
import 'package:silent/src/domain/usecases/get_sp_secret_usecase.dart';
import 'package:silent/src/domain/usecases/resolve_sp_instance_usecase.dart';
import 'package:silent/src/domain/usecases/scan_sp_wallet_usecase.dart';
import 'package:bull_logger/bull_logger.dart';
import 'package:meta/meta.dart';
import 'package:secrets/secrets.dart' show Secret;

/// Orchestrates SP wallet creation for the setup flow: gate on superuser +
/// dev mode, block a double setup, clear any stale revoked state, then create
/// the on-disk account, owned by the seed of the default Bitcoin wallet.
///
/// There is one instance per installation. A view that does not hold its owner
/// seed sees no instance, and its setup is refused with the generic create
/// failure: the instance on disk is never replaced or cleaned up from there.
///
/// Runs under [SpSessionGuard], like every other account mutation, so two
/// setups never both see "absent" and a failed one's rollback never removes
/// the config of another.
class CreateSpWalletUsecase {
  final GetSpSecretUsecase _getSpSecretUsecase;
  final Preferences _settingsRepository;
  final SpAccountRepository _repository;
  final SpAccountFilesPort _files;
  final SpBackendConfigRepository _configRepository;
  final ResolveSpInstanceUsecase _instances;
  final ScanSpWalletUsecase _scanSpWalletUsecase;
  final SpSessionGuard _guard;

  CreateSpWalletUsecase({
    SpSessionGuard? guard,
    required this._getSpSecretUsecase,
    required this._settingsRepository,
    required this._repository,
    required this._files,
    required this._configRepository,
    required this._instances,
    required this._scanSpWalletUsecase,
  }) : _guard = guard ?? SpSessionGuard();

  /// [scanFromNow] seeds the scan cursor at the current tip so the wallet skips
  /// its history. Leave it false to let the user pick a start height instead.
  @useResult
  Future<Result<void, SilentFailure>> execute({
    required BitcoinNetwork network,
    required String blindbitUrl,
    required String electrumUrl,
    required bool scanFromNow,
    ({Fingerprint parent, bool Function() current})? recovery,
  }) {
    // The view that asked, captured before waiting for the guard.
    final generation = _configRepository.setUpGeneration;
    return _guard.exclusive(
      () => _create(
        generation: generation,
        network: network,
        blindbitUrl: blindbitUrl,
        electrumUrl: electrumUrl,
        scanFromNow: scanFromNow,
        recovery: recovery,
      ),
    );
  }

  Future<Result<void, SilentFailure>> _create({
    required int generation,
    required BitcoinNetwork network,
    required String blindbitUrl,
    required String electrumUrl,
    required bool scanFromNow,
    required ({Fingerprint parent, bool Function() current})? recovery,
  }) async {
    // Checked before every step that writes: a view change at any await in
    // between refuses the setup with nothing touched.
    bool stale() =>
        _configRepository.setUpGeneration != generation ||
        (recovery != null && !recovery.current());
    if (stale()) return _createFailure();
    // Whether this create wrote a config a failure must undo.
    var saved = false;
    // Outer boundary: any Exception from the settings/secret/sentinel/save reads
    // becomes an Err so execute() is total.
    try {
      final settingsRead = await _settingsRepository.fetch();
      final settings = settingsRead.fold((value) => value, (_) => null);
      if (settings == null) return _preferencesReadFailure();
      if (settings.isSuperuser != true) {
        return const Err(SilentRequiresSuperuser());
      }
      if (settings.isDevModeEnabled != true) {
        return const Err(SilentRequiresDevMode());
      }

      final active = BitcoinNetwork.values.firstWhere(
        (network) => network.env == settings.environment.networkEnv,
      );
      if (network != active) {
        log.warning('Capability refused feature=sp reason=unsupported');
        return const Err(SilentUnsupportedNetwork());
      }
      if (!NetworkCapabilities.supports(
        network,
        NetworkCapability.silentPayments,
      )) {
        log.warning('Capability refused feature=sp reason=unsupported');
        return const Err(SilentUnsupportedNetwork());
      }

      final bool hasSentinel;
      switch (await _files.hasRevokedSentinel()) {
        case Err(:final failure):
          return Err(failure);
        case Ok(:final value):
          hasSentinel = value;
      }

      // A stored config with no revoke sentinel means the wallet is already set
      // up; refuse a second setup. A failed read is Err, like the sentinel read
      // above: reading it as "no wallet" would run this create over a live one.
      final SpInstance stored;
      switch (await _instances.execute()) {
        case Err(:final failure):
          return Err(failure);
        case Ok(value: SpInstanceHidden()):
          return _createFailure();
        case Ok(:final value):
          stored = value;
      }
      final storedConfig = stored.visibleConfig;
      if (storedConfig != null && storedConfig.network != network) {
        return const Err(SilentUnsupportedNetwork());
      }
      if (recovery != null) {
        if (!recovery.current() || hasSentinel || _repository.hasSession) {
          return const Err(
            SilentUnexpected('Silent recovery scope unavailable'),
          );
        }
        switch (await _files.accountDirExists()) {
          case Err(:final failure):
            return Err(failure);
          case Ok(value: true):
            return const Err(
              SilentAlreadySetUp('Silent account directory exists'),
            );
          case Ok():
            break;
        }
      }
      if (!hasSentinel && storedConfig != null) {
        return const Err(SilentAlreadySetUp('SP wallet already set up'));
      }
      // Account files or backups without a config have no provable owner: a
      // new account would open them with this view's seed and a later revoke
      // would erase them. Leave them alone and refuse.
      if (stored is SpInstanceAbsent) {
        for (final present in [
          _files.accountDirExists,
          () => _files.hasBackups(),
        ]) {
          switch (await present()) {
            case Err(:final failure):
              return Err(failure);
            case Ok(value: true):
              return _createFailure();
            case Ok():
              break;
          }
        }
      }

      // Clear stale revoked state left by a failed revoke delete: the dir may
      // still hold an account.sqlite + sentinel. Leaving it would make setup
      // "succeed" yet be unreachable, since loads are blocked while the
      // sentinel exists.
      final Fingerprint owner;
      switch (await _getSpSecretUsecase.defaultOwner(network)) {
        case Ok(:final value):
          owner = value;
        case Err(:final failure):
          return Err(failure);
      }
      final Secret secret;
      switch (await _getSpSecretUsecase.forOwner(owner, network)) {
        case Ok(:final value):
          secret = value;
        case Err(:final failure):
          return Err(failure);
      }

      if (recovery != null &&
          (secret.id != recovery.parent || !recovery.current())) {
        return const Err(SilentUnexpected('Silent recovery scope unavailable'));
      }
      if (!await _unchanged(stored)) {
        return const Err(SilentUnsupportedNetwork());
      }
      if (await _checkActive(network) case final Err<void, SilentFailure> err) {
        return err;
      }
      // An interrupted revoke left its marker in the directory or its durable
      // mark on the record. Setup completes it before anything new is written.
      final revokedResidue =
          hasSentinel || (stored is SpInstanceOwned && stored.revoked);
      if (revokedResidue) {
        // Clearing stale state deletes files: only an instance this view owns
        // may be cleared, never residue without a readable owner.
        if (stored is! SpInstanceOwned) return _createFailure();
        if (stale()) return _createFailure();
        final previous = stored.owner;
        // The durable proof first: while the previous owner's record exists it
        // says revoked, so a crash below never lets that account reopen.
        if (await _configRepository.markRevoked() case Err(:final failure)) {
          return Err(failure);
        }
        // The new account may belong to another seed than the revoked one, so
        // the revoke is completed first, the previous owner's backups included
        // (this view owns it); backups of any other seed stay.
        if (await _files.deleteOrphanBackups(owner: previous) case Err(
          :final failure,
        )) {
          return Err(
            SilentSetupCleanupFailed(
              'Failed to clear stale SP backups: ${failure.logMessage}',
            ),
          );
        }
        if (await _files.deleteAccountDir() case Err(:final failure)) {
          return Err(
            SilentSetupCleanupFailed(
              'Failed to clear stale SP wallet state: ${failure.logMessage}',
            ),
          );
        }
        // Refuse rather than hand the instance to a new owner while any
        // backup of the previous one remains.
        switch (await _files.hasBackups(owner: previous)) {
          case Ok(value: false):
            break;
          case Ok():
            return _createFailure();
          case Err(:final failure):
            return Err(failure);
        }
      }

      // Validated here, before the FFI create, so the same checked config is
      // used to create and then saved. `parse` reports a broken invariant as
      // Err: the constructor throws an ArgumentError, which is an Error and so
      // would escape the `on Exception` boundary below.
      final SpBackendConfig config;
      switch (SpBackendConfig.parse(
        network: network,
        blindbitUrl: blindbitUrl,
        electrumUrl: electrumUrl,
        // Discover all historical amounts even if the old installation used
        // a smaller threshold than the current setup default.
        minScanAmountSat: recovery == null
            ? SpConfig.defaultMinScanAmountSat
            : 0,
      )) {
        case Err(:final failure):
          return Err(failure);
        case Ok(:final value):
          config = value;
      }
      // Persist the backend config BEFORE the FFI create so a successful create
      // always implies a matching saved config (the FFI create path writes no
      // reloadable config file). Mirrors recreate.
      if (stale()) return _createFailure();
      saved = true;
      if (await _configRepository.saveOwned(config, owner) case Err(
        :final failure,
      )) {
        return Err(failure);
      }
      if (recovery != null && !recovery.current()) {
        final rollback = await _configRepository.delete();
        if (rollback case Err(:final failure)) return Err(failure);
        return const Err(SilentUnexpected('Silent recovery scope unavailable'));
      }
      final created = await _repository.createFromSecret(
        network: config.network,
        secret: secret,
        blindbitUrl: config.blindbitUrl,
        electrumUrl: config.electrumUrl,
        fetchConcurrencyFactor: config.fetchConcurrencyFactor,
        matchConcurrencyFactor: config.matchConcurrencyFactor,
        minScanAmountSat: config.minScanAmountSat,
      );
      if (created case Err(:final failure)) {
        await _rollback(stale);
        // Forwarded as-is: no SP failure text is derived from the secret.
        return Err(failure);
      }
      saved = false;
      // Set before returning so a redirect in the same turn as the navigation
      // that follows already sees the wallet as set up.
      if (await _checkActive(network) case final Err<void, SilentFailure> err) {
        return err;
      }
      if (scanFromNow) await _seedScanCursor();
      if (await _checkActive(network) case final Err<void, SilentFailure> err) {
        return err;
      }
      // A view change while creating leaves the cache to the next check.
      if (_configRepository.setUpGeneration == generation) {
        _configRepository.setIsSetUpNow(isSetUp: true);
      }
      return const Ok(null);
    } on Exception catch (_) {
      if (saved) await _rollback(stale);
      // Fixed text: this block opens the account from the secret, so the
      // caught exception never reaches a log.
      return const Err(SilentUnexpected('SP wallet create failed'));
    }
  }

  /// Undo a failed native create, still under the guard: before it, no account
  /// dir existed (absent instances refuse leftover files, a revoked one had
  /// them cleared), so whatever is on disk now was written by this create.
  /// Remove those files and then the config, leaving not-set-up; never a dir
  /// without a config. After a view change, or when the files cannot be
  /// removed, keep both: the instance stays whole and owned by its seed.
  Future<void> _rollback(bool Function() stale) async {
    if (stale()) {
      log.warning('CreateSpWalletUsecase: view changed, failed create kept');
      return;
    }
    if (await _repository.dispose() case Err()) {
      log.warning(
        'CreateSpWalletUsecase: rollback could not close the account',
      );
      return;
    }
    if (await _files.deleteAccountDir() case Err()) {
      log.warning('CreateSpWalletUsecase: rollback could not remove its files');
      return;
    }
    if (await _configRepository.delete() case Err(:final failure)) {
      log.warning(
        'CreateSpWalletUsecase: config rollback delete failed: '
        '${failure.logMessage}',
      );
    }
  }

  // The instance must still be the one captured before the secret read: a
  // revoke, another create or a view change in between refuses this one.
  Future<bool> _unchanged(SpInstance captured) async =>
      switch ((captured, await _instances.execute())) {
        (SpInstanceAbsent(), Ok(value: SpInstanceAbsent())) => true,
        (
          SpInstanceOwned(:final config, :final owner),
          Ok(value: SpInstanceOwned(config: final now, owner: final nowOwner)),
        ) =>
          now == config && nowOwner == owner,
        _ => false,
      };

  Future<Result<void, SilentFailure>> _checkActive(
    BitcoinNetwork network,
  ) async {
    final read = await _settingsRepository.fetch();
    final settings = read.fold((value) => value, (_) => null);
    if (settings == null) return _preferencesReadFailure();
    final active =
        settings.isSuperuser == true &&
        settings.isDevModeEnabled == true &&
        network.env == settings.environment.networkEnv &&
        NetworkCapabilities.supports(network, NetworkCapability.silentPayments);
    return active ? const Ok(null) : const Err(SilentUnsupportedNetwork());
  }

  Err<void, SilentFailure> _preferencesReadFailure() => _createFailure();

  Err<void, SilentFailure> _createFailure() =>
      const Err(SilentUnexpected('SP wallet create failed'));

  /// Scan tip to tip, which covers roughly no blocks and exists only to record
  /// a cursor. A failure leaves the cursor unset, which just means the user
  /// starts the first scan by hand, so it must not fail a setup whose wallet
  /// and config already exist.
  Future<void> _seedScanCursor() async {
    try {
      final int tip;
      switch (await _repository.currentBlockHeight()) {
        case Err(:final failure):
          log.warning('SP scan cursor seed failed: ${failure.logMessage}');
          return;
        case Ok(:final value):
          tip = value;
      }
      final result = await _scanSpWalletUsecase.execute(startHeight: tip);
      if (result case Err(:final failure)) {
        log.warning('SP scan cursor seed failed: ${failure.logMessage}');
      }
    } catch (e) {
      log.warning('SP scan cursor seed failed: $e');
    }
  }
}
