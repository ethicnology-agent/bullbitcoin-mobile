import 'package:silent/src/domain/usecases/get_sp_feature_gate_usecase.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/repositories/sp_account_repository.dart';
import 'package:silent/src/domain/ports/sp_account_files_port.dart';
import 'package:silent/src/domain/usecases/resolve_sp_instance_usecase.dart';
import 'package:silent/src/domain/entities/sp_instance.dart';
import 'package:silent/src/domain/usecases/get_sp_secret_usecase.dart';
import 'package:silent/src/domain/entities/sp_backend_config.dart';
import 'package:silent/src/domain/entities/sp_wallet.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:secrets/secrets.dart' show Secret;

/// Establishes the live SP session, reconstructing it via `createFromSecret`
/// from the persisted backend config (the FFI create path never writes a
/// reloadable config file, so `SpAccount.load` cannot be used).
///
/// Returns null when the wallet is not set up: a `.revoked` sentinel is present,
/// no backend config is stored, or the active view does not hold the seed that
/// owns it. The session always opens from the owner seed. Reconstruction
/// reuses the on-disk sqlite stores, so balance and history survive.
///
/// Registered as a singleton so the in-flight guard serializes establishment:
/// concurrent callers (the SP shell `load()` and the wallet-side refresh on cold
/// start) share one `createFromSecret` instead of racing two live sessions.
class EnsureSpSessionUsecase {
  final GetSpFeatureGateUsecase _getSpFeatureGateUsecase;
  final SpAccountRepository _repository;
  final SpAccountFilesPort _files;
  final ResolveSpInstanceUsecase _instances;
  final GetSpSecretUsecase _getSpSecretUsecase;

  EnsureSpSessionUsecase({
    required this._getSpFeatureGateUsecase,
    required this._repository,
    required this._files,
    required this._instances,
    required this._getSpSecretUsecase,
  });

  Future<Result<SilentWallet?, SilentFailure>>? _inFlight;

  static const _viewChanged = Err<SilentWallet?, SilentFailure>(
    SilentUnexpected('SP view changed while opening'),
  );

  /// `Ok(null)` when the wallet is not set up (revoked, no config, or a
  /// teardown is running); `Err` when a read or the establishment failed.
  ///
  /// [allowDuringTeardown] is for the one caller that runs *inside* a teardown
  /// it owns: a failed recreate rolling back has to re-establish the previous
  /// session while its own bracket is still held.
  Future<Result<SilentWallet?, SilentFailure>> execute({
    bool allowDuringTeardown = false,
  }) async {
    // The view that asked: the recovery below moves and deletes backups, so
    // it runs only while this view is still the active one.
    final generation = _instances.viewGeneration;
    if (!await _getSpFeatureGateUsecase.execute(allowUnconfigured: true)) {
      return const Err(SilentUnsupportedNetwork());
    }
    final SpInstanceOwned instance;
    switch (await _instances.execute()) {
      case Err(:final failure):
        return Err(failure);
      // A revoked instance is never reopened, whatever is left on disk.
      case Ok(value: final SpInstanceOwned owned) when !owned.revoked:
        instance = owned;
      case Ok():
        return const Ok(null);
    }
    final config = instance.config;
    if (!await _getSpFeatureGateUsecase.execute(config: config)) {
      return const Err(SilentUnsupportedNetwork());
    }
    if (!allowDuringTeardown && _repository.teardownInProgress) {
      return const Ok(null);
    }
    if (_repository.hasSession) {
      switch (await _files.hasRevokedSentinel()) {
        case Err(:final failure):
          return Err(failure);
        case Ok(value: true):
          if (await _repository.dispose() case Err(:final failure)) {
            return Err(failure);
          }
          return const Ok(null);
        case Ok():
          break;
      }
      return _snapshot(config);
    }
    // Share native establishment, but each caller revalidates its own captured
    // config after waiting. Another caller's admitted context is not ours.
    final pending = _inFlight ??=
        _establish(
          generation: generation,
          instance: instance,
          allowDuringTeardown: allowDuringTeardown,
        ).whenComplete(() {
          _inFlight = null;
        });
    final result = await pending;
    // The view may have changed while the account opened: a session the
    // active view does not own, or cannot be shown to own, never stays open
    // behind it, inside a teardown or not.
    if (result case Ok(value: _?)) {
      switch (await _instances.execute()) {
        case Ok(value: SpInstanceOwned(:final owner))
            when owner == instance.owner:
          break;
        case final other:
          if (await _repository.dispose() case Err(:final failure)) {
            return Err(failure);
          }
          // An unreadable scope is a failure, never "not set up".
          return switch (other) {
            Err(:final failure) => Err(failure),
            Ok() => const Ok(null),
          };
      }
    }
    if (!await _getSpFeatureGateUsecase.execute(config: config)) {
      return const Err(SilentUnsupportedNetwork());
    }
    switch (result) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: null):
        return const Ok(null);
      case Ok():
        return _snapshot(config);
    }
  }

  Future<Result<SilentWallet?, SilentFailure>> _snapshot(
    SpBackendConfig config,
  ) async {
    switch (_repository.network()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value) when value == config.network:
        break;
      case Ok():
        return const Err(SilentUnsupportedNetwork());
    }
    final snapshot = _repository.snapshot();
    if (!await _getSpFeatureGateUsecase.execute(config: config)) {
      return const Err(SilentUnsupportedNetwork());
    }
    return switch (snapshot) {
      Err(:final failure) => Err(failure),
      Ok(value: final wallet) => Ok(
        SilentWallet(
          network: config.network,
          spAddress: wallet.spAddress,
          balance: wallet.balance,
          isScanning: wallet.isScanning,
          hasPendingScan: wallet.hasPendingScan,
          isPendingScanPaused: wallet.isPendingScanPaused,
          lastScannedHeight: wallet.lastScannedHeight,
        ),
      ),
    };
  }

  Future<Result<SilentWallet?, SilentFailure>> _establish({
    required int generation,
    required SpInstanceOwned instance,
    required bool allowDuringTeardown,
  }) async {
    final config = instance.config;
    if (!allowDuringTeardown && _repository.teardownInProgress) {
      return const Ok(null);
    }
    // A recreate that crashed between the backup and the create left no account
    // dir and a backup beside it; put it back before anything reads the dir, so
    // the wallet is recovered instead of re-created empty.
    if (_instances.viewGeneration != generation) return _viewChanged;
    final bool adopted;
    switch (await _files.adoptNewestBackup(owner: instance.owner)) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        adopted = value;
    }
    // A `.revoked` sentinel means a prior revoke deleted (or tried to) this
    // wallet; never reload it.
    switch (await _files.hasRevokedSentinel()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: true):
        return const Ok(null);
      case Ok():
        break;
    }

    if (!adopted) {
      switch (await _files.accountDirExists()) {
        case Err(:final failure):
          return Err(failure);
        case Ok(value: true):
          break;
        case Ok(value: false):
          // Backups and tombstones may still hold data. Without an account
          // directory or a recoverable backup, opening could create it empty.
          switch (await _files.hasBackups()) {
            case Err(:final failure):
              return Err(failure);
            case Ok(value: true):
              return const Err(SilentUnexpected('SP backup recovery failed'));
            case Ok(value: false):
              break;
          }
      }
    }

    final Secret secret;
    try {
      switch (await _getSpSecretUsecase.forOwner(
        instance.owner,
        config.network,
      )) {
        case Ok(:final value):
          secret = value;
        case Err(:final failure):
          return Err(failure);
      }
    } on Exception catch (_) {
      // Fixed text: this block reads the secret, so the caught exception never
      // reaches a log.
      return const Err(SilentUnexpected('SP session establish failed'));
    }

    if (!await _getSpFeatureGateUsecase.execute(config: config)) {
      return const Err(SilentUnsupportedNetwork());
    }
    // Recheck after the last await so a settings update or revoke cannot start
    // during the gate read and then race this open.
    if (!allowDuringTeardown && _repository.teardownInProgress) {
      return const Ok(null);
    }
    if (_instances.viewGeneration != generation) return _viewChanged;
    final created = await _repository.createFromSecret(
      network: config.network,
      secret: secret,
      blindbitUrl: config.blindbitUrl,
      electrumUrl: config.electrumUrl,
      fetchConcurrencyFactor: config.fetchConcurrencyFactor,
      matchConcurrencyFactor: config.matchConcurrencyFactor,
      minScanAmountSat: config.minScanAmountSat,
    );
    if (created case Err(:final failure)) return Err(failure);
    return _snapshot(config);
  }
}
