import 'package:bull_logger/bull_logger.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/entities/sp_backend_config.dart';
import 'package:silent/src/domain/entities/sp_instance.dart';
import 'package:silent/src/domain/ports/sp_account_files_port.dart';
import 'package:silent/src/domain/repositories/sp_account_repository.dart';
import 'package:silent/src/domain/repositories/sp_backend_config_repository.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/sp_session_guard.dart';
import 'package:silent/src/domain/usecases/ensure_sp_session_usecase.dart';
import 'package:silent/src/domain/usecases/get_sp_feature_gate_usecase.dart';
import 'package:silent/src/domain/usecases/is_sp_scanning_usecase.dart';
import 'package:silent/src/domain/usecases/resolve_sp_instance_usecase.dart';

/// Reconfigures the native session without replacing the wallet on disk.
class UpdateSpBackendConfigUsecase {
  final GetSpFeatureGateUsecase _gate;
  final SpAccountRepository _account;
  final SpAccountFilesPort _files;
  final SpBackendConfigRepository _configs;
  final ResolveSpInstanceUsecase _instances;
  final EnsureSpSessionUsecase _ensureSession;
  final IsSpScanningUsecase _isScanning;
  final SpSessionGuard _guard;

  UpdateSpBackendConfigUsecase({
    required this._gate,
    required this._account,
    required this._files,
    required this._configs,
    required this._instances,
    required this._ensureSession,
    required this._isScanning,
    required this._guard,
  });

  @useResult
  Future<Result<bool, SilentFailure>> execute({
    required BitcoinNetwork network,
    String? blindbitUrl,
    String? electrumUrl,
    int? fetchConcurrencyFactor,
    int? matchConcurrencyFactor,
    int? minScanAmountSat,
  }) {
    // The view that asked, captured before waiting for the guard and checked
    // again before the teardown: a view change refuses with nothing touched.
    final generation = _configs.setUpGeneration;
    bool stale() => _configs.setUpGeneration != generation;
    return _guard.exclusive(() async {
      if (stale()) {
        return const Err(SilentUnexpected('SP backend update failed'));
      }
      final previous = await _instances.execute();
      return switch (previous) {
        Err(:final failure) => Err(failure),
        Ok(value: SpInstanceAbsent() || SpInstanceHidden()) => const Err(
          SilentNotSetUp(),
        ),
        Ok(value: SpInstanceOwned(revoked: true)) => const Err(
          SilentNotSetUp(),
        ),
        Ok(value: SpInstanceOwned(:final config, :final owner)) => _update(
          owner: owner,
          stale: stale,
          previous: config,
          network: network,
          next: SpBackendConfig.parse(
            network: network,
            blindbitUrl: blindbitUrl ?? config.blindbitUrl,
            electrumUrl: electrumUrl ?? config.electrumUrl,
            fetchConcurrencyFactor:
                fetchConcurrencyFactor ?? config.fetchConcurrencyFactor,
            matchConcurrencyFactor:
                matchConcurrencyFactor ?? config.matchConcurrencyFactor,
            minScanAmountSat: minScanAmountSat ?? config.minScanAmountSat,
          ),
        ),
      };
    });
  }

  Future<Result<bool, SilentFailure>> _update({
    required Fingerprint owner,
    required bool Function() stale,
    required SpBackendConfig previous,
    required BitcoinNetwork network,
    required Result<SpBackendConfig, SilentFailure> next,
  }) async {
    switch (next) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: final config):
        if (network != previous.network) {
          return const Err(SilentUnsupportedNetwork());
        }
        switch (await _gate.check(network: network, config: previous)) {
          case Err(:final failure):
            return Err(failure);
          case Ok(value: false):
            return const Err(SilentUnsupportedNetwork());
          case Ok():
            break;
        }
        if (config == previous) return const Ok(false);
        if (_isScanning.execute()) return const Err(SilentScanBusy());
        // The recovery below moves and deletes backups: only for the view
        // that asked.
        if (stale()) return _viewChanged;
        if (await _files.adoptNewestBackup(owner: owner) case Err(
          :final failure,
        )) {
          return Err(failure);
        }
        switch (await _files.hasRevokedSentinel()) {
          case Err(:final failure):
            return Err(failure);
          case Ok(value: true):
            return const Err(SilentNotSetUp());
          case Ok():
            break;
        }
        switch (await _files.accountDirExists()) {
          case Err(:final failure):
            return Err(failure);
          case Ok(value: false):
            return const Err(SilentNotSetUp());
          case Ok():
            break;
        }
        switch (await _gate.check(network: network, config: previous)) {
          case Err(:final failure):
            return Err(failure);
          case Ok(value: false):
            return const Err(SilentUnsupportedNetwork());
          case Ok():
            break;
        }
        if (_isScanning.execute()) return const Err(SilentScanBusy());
        if (stale()) return _viewChanged;
        _account.beginTeardown();
        try {
          if (await _account.dispose() case Err(:final failure)) {
            return Err(failure);
          }
          final result = await _saveAndReopen(config, stale);
          if (result case Err()) {
            if (!await _restore(previous, stale)) {
              return const Err(SilentBackendRollbackFailed());
            }
          }
          return result;
        } finally {
          _account.endTeardown();
        }
    }
  }

  static const _viewChanged = Err<bool, SilentFailure>(
    SilentUnexpected('SP backend update failed'),
  );

  // Each write is preceded by a view check; a change after the reopen counts
  // as a failure, so the caller closes the session and restores the config.
  Future<Result<bool, SilentFailure>> _saveAndReopen(
    SpBackendConfig config,
    bool Function() stale,
  ) async {
    try {
      if (stale()) return _viewChanged;
      if (await _configs.save(config) case Err(:final failure)) {
        return Err(failure);
      }
      if (stale()) return _viewChanged;
      final reopened = switch (await _ensureSession.execute(
        allowDuringTeardown: true,
      )) {
        Err(:final failure) => Err<bool, SilentFailure>(failure),
        Ok(value: null) => const Err<bool, SilentFailure>(SilentNotSetUp()),
        Ok() => const Ok<bool, SilentFailure>(true),
      };
      if (stale()) return _viewChanged;
      return reopened;
    } on Exception {
      return const Err(SilentUnexpected('SP backend update failed'));
    }
  }

  /// Close whatever the failed update opened and put the previous config
  /// back: that only reverts this update's own write. The previous session is
  /// reopened only while the asking view is still active; otherwise the
  /// account stays closed for the next view to resolve.
  Future<bool> _restore(SpBackendConfig previous, bool Function() stale) async {
    try {
      if (await _account.dispose() case Err()) {
        log.warning('SP backend rollback could not close the new session');
        return false;
      }
      final unchanged = switch (await _configs.fetchOrNull()) {
        Ok(:final value) => value == previous,
        Err() => false,
      };
      if (!unchanged) {
        if (await _configs.save(previous) case Err()) {
          log.warning('SP backend rollback could not restore configuration');
          return false;
        }
      }
      if (stale()) return true;
      if (await _gate.check(network: previous.network, config: previous)
          case Ok(value: true)) {
        if (stale()) return true;
        switch (await _ensureSession.execute(allowDuringTeardown: true)) {
          case Ok(value: _?) when stale():
            // Reopened for a view that is no longer active: close it again.
            return switch (await _account.dispose()) {
              Ok() => true,
              Err() => false,
            };
          case Ok(value: _?):
            return true;
          case _:
            log.warning('SP backend rollback could not reopen the old session');
            return false;
        }
      }
      return false;
    } on Exception {
      log.warning('SP backend rollback failed');
      return false;
    }
  }
}
