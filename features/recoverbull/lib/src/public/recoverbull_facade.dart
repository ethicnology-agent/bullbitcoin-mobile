import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart' show VaultKey;

import '../domain/entities/encrypted_vault.dart';
import '../domain/wallet_backup_usage.dart';
import '../domain/entities/vault_backup.dart';
import '../domain/entities/vault_context.dart';
import '../domain/entities/vault_recovery.dart';
import '../domain/entities/backup_status.dart';
import '../domain/entities/backup_settings.dart';
import '../domain/entities/vault_completion.dart';
import '../domain/usecases/manage_backup_settings_usecase.dart';
import '../domain/usecases/parse_vault_usecase.dart';
import '../domain/usecases/recover_server_vault_usecase.dart';
import '../domain/usecases/read_backup_status_usecase.dart';
import '../domain/usecases/check_backup_server_usecase.dart';
import '../domain/usecases/start_backup_monitoring_usecase.dart';
import '../domain/recoverbull_failure.dart';
import '../domain/usecases/check_recoverbull_available_usecase.dart';
import '../domain/usecases/create_vault_usecase.dart';
import '../domain/usecases/restore_vault_usecase.dart';
import '../domain/usecases/test_vault_usecase.dart';

final class RecoverBullFacade {
  final CreateVaultUsecase _create;
  final TestVaultUsecase _test;
  final RestoreVaultUsecase _restore;
  final ReadBackupStatusUsecase? _status;
  final StartBackupMonitoringUsecase? _coldStart;
  final CheckBackupServerUsecase? _checkServer;
  final ParseVaultUsecase? _parse;
  final ManageBackupSettingsUsecase? _settings;
  final RecoverServerVaultUsecase? _recoverServer;
  final Future<Result<SecretBackupProjection, RecoverBullFailure>> Function(
    Fingerprint,
  )?
  _backupProjection;
  final Future<Result<bool, RecoverBullFailure>> Function()? _backupWarning;
  final CheckRecoverBullAvailableUsecase _available;

  @internal
  const RecoverBullFacade(
    this._available,
    this._create,
    this._test,
    this._restore, [
    this._status,
    this._coldStart,
    this._checkServer,
    this._parse,
    this._settings,
    this._recoverServer,
    this._backupProjection,
    this._backupWarning,
  ]);

  /// Whether RecoverBull may run now: false while a PIN protects a build with
  /// multiple views (R3). Every operation below decides again and refuses with
  /// [RecoverBullUnavailableFailure].
  Future<bool> available() => _available.execute();

  /// [available] again after each credential command, so an entry shown
  /// before a PIN existed hides at once.
  Stream<bool> availabilityChanges() => _available.changes();

  Future<Result<T, RecoverBullFailure>> _admitted<T>(
    Future<Result<T, RecoverBullFailure>> Function() operation,
  ) async {
    if (!await available()) return const Err(RecoverBullUnavailableFailure());
    return operation();
  }

  /// Whether the active foreground defaults need a backup warning.
  @useResult
  Future<Result<bool, RecoverBullFailure>> backupWarningNeeded() => _admitted(
    () =>
        _backupWarning?.call() ??
        Future.value(const Err(RecoverBullJournalFailure())),
  );

  Future<Result<SecretBackupProjection, RecoverBullFailure>> backupProjection(
    Fingerprint fingerprint,
  ) => _admitted(
    () =>
        _backupProjection?.call(fingerprint) ??
        Future.value(const Err(RecoverBullJournalFailure())),
  );

  Future<Result<BackupStatus, RecoverBullFailure>> status(
    VaultContext context,
  ) => _admitted(
    () =>
        _status?.execute(context) ??
        Future.value(const Err(RecoverBullJournalFailure())),
  );

  /// Starts backup monitoring at a cold start, unless RecoverBull is off.
  Future<void> checkAtColdStart() async {
    if (!await available()) return;
    await _coldStart?.execute();
  }

  Future<Result<bool, RecoverBullFailure>> checkServer() => _admitted(
    () =>
        _checkServer?.execute() ??
        Future.value(const Err(RecoverBullJournalFailure())),
  );

  Result<EncryptedVault, RecoverBullFailure> parseVault(String document) =>
      _parse?.execute(document) ?? const Err(VaultInvalidFailure());

  Future<Result<BackupSettings, RecoverBullFailure>> settings() => _admitted(
    () =>
        _settings?.execute(const ReadBackupSettings()) ??
        Future.value(const Err(RecoverBullJournalFailure())),
  );

  Future<Result<BackupSettings, RecoverBullFailure>> acceptServer(
    Uri displayedServer,
  ) => _admitted(
    () =>
        _settings?.execute(AcceptBackupServer(displayedServer)) ??
        Future.value(const Err(RecoverBullJournalFailure())),
  );

  Future<Result<VaultCompletion, RecoverBullFailure>> recoverFromServer({
    required EncryptedVault vault,
    required String password,
    String passphrase = '',
    bool allowUnverified = false,
  }) => _admitted(
    () =>
        _recoverServer?.execute(
          vault: vault,
          password: password,
          passphrase: passphrase,
          allowUnverified: allowUnverified,
        ) ??
        Future.value(const Err(RecoverBullJournalFailure())),
  );

  @visibleForTesting
  Future<Result<VaultBackup, RecoverBullFailure>> create({
    bool passphraseWarningAccepted = false,
  }) => _admitted(
    () => _create.execute(passphraseWarningAccepted: passphraseWarningAccepted),
  );

  @visibleForTesting
  Future<Result<VaultContext, RecoverBullFailure>> test({
    required EncryptedVault vault,
    required VaultKey key,
    String passphrase = '',
  }) => _admitted(
    () => _test.execute(vault: vault, key: key, passphrase: passphrase),
  );

  @visibleForTesting
  Future<Result<VaultRecovery, RecoverBullFailure>> restore({
    required EncryptedVault vault,
    required VaultKey key,
    required BitcoinNetwork network,
    required bool Function() cancelled,
    String passphrase = '',
    bool allowUnverified = false,
  }) => _admitted(
    () => _restore.execute(
      vault: vault,
      key: key,
      network: network,
      cancelled: cancelled,
      passphrase: passphrase,
      allowUnverified: allowUnverified,
    ),
  );
}
