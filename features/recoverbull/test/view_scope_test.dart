import 'dart:async';
import 'dart:typed_data';

import 'package:bull_recoverbull/src/domain/entities/backup_monitoring.dart';
import 'package:bull_recoverbull/src/domain/entities/backup_status.dart';
import 'package:bull_recoverbull/src/domain/entities/drive_file_metadata.dart';
import 'package:bull_recoverbull/src/domain/entities/encrypted_vault.dart';
import 'package:bull_recoverbull/src/domain/entities/vault_backup.dart';
import 'package:bull_recoverbull/src/domain/entities/vault_context.dart';
import 'package:bull_recoverbull/src/domain/entities/vault_recovery.dart';
import 'package:bull_recoverbull/src/domain/recoverbull_failure.dart';
import 'package:bull_recoverbull/src/domain/recoverbull_view_scope.dart';
import 'package:bull_recoverbull/src/domain/recoverbull_wallet_port.dart';
import 'package:bull_recoverbull/src/domain/repositories/attempt_monitoring_repository.dart';
import 'package:bull_recoverbull/src/domain/repositories/backup_metadata_repository.dart';
import 'package:bull_recoverbull/src/domain/repositories/google_drive_repository.dart';
import 'package:bull_recoverbull/src/domain/repositories/vault_repository.dart';
import 'package:bull_recoverbull/src/domain/usecases/acknowledge_backup_alerts_usecase.dart';
import 'package:bull_recoverbull/src/domain/usecases/create_vault_usecase.dart';
import 'package:bull_recoverbull/src/domain/usecases/delete_drive_vault_usecase.dart';
import 'package:bull_recoverbull/src/domain/usecases/discover_drive_backups_usecase.dart';
import 'package:bull_recoverbull/src/domain/usecases/export_drive_vault_usecase.dart';
import 'package:bull_recoverbull/src/domain/usecases/list_drive_vaults_usecase.dart';
import 'package:bull_recoverbull/src/domain/usecases/read_backup_status_usecase.dart';
import 'package:bull_recoverbull/src/domain/usecases/read_drive_vault_usecase.dart';
import 'package:bull_recoverbull/src/domain/usecases/restore_vault_usecase.dart';
import 'package:bull_recoverbull/src/domain/usecases/test_vault_usecase.dart';
import 'package:bull_recoverbull/src/domain/usecases/watch_backup_monitoring_usecase.dart';
import 'package:file_system/file_system.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart' show VaultKey;

final _visible = Fingerprint('0000000a');
final _hidden = Fingerprint('0000000b');

void main() {
  final key = VaultKey('11' * 32);
  final vault = EncryptedVault(
    id: '11' * 32,
    salt: '22' * 16,
    ciphertext: List.filled(64, 0),
    createdAt: DateTime.utc(2026),
  );
  final file = DriveFileMetadata(
    id: 'file',
    name: '2026-01-01_encrypted_vault.json',
    createdTime: DateTime.utc(2026),
  );

  group('vaults of the active view', () {
    test('creating a vault for a seed outside the view finds no '
        'wallet', () async {
      final vaults = _Vaults();

      final result = await CreateVaultUsecase(
        vaults,
        _Wallets(_hidden),
        _View.of({_visible}),
      ).execute();

      expect(_failure(result), isA<VaultWalletMissingFailure>());
      expect(vaults.created, isEmpty);
    });

    test('a held seed creates its vault', () async {
      final vaults = _Vaults();

      await CreateVaultUsecase(
        vaults,
        _Wallets(_visible),
        _View.of({_visible}),
      ).execute();

      expect(vaults.created, [_visible]);
    });

    test('an unreadable view is a visible failure', () async {
      final vaults = _Vaults();

      final result = await CreateVaultUsecase(
        vaults,
        _Wallets(_visible),
        _View.broken(),
      ).execute();

      expect(_failure(result), isA<VaultStorageFailure>());
      expect(vaults.created, isEmpty);
    });

    test('testing a vault against a seed outside the view finds no '
        'wallet', () async {
      final vaults = _Vaults();

      final result = await TestVaultUsecase(
        vaults,
        _Wallets(_hidden),
        _View.of({_visible}),
      ).execute(vault: vault, key: key);

      expect(_failure(result), isA<VaultWalletMissingFailure>());
      expect(vaults.inspected, 0, reason: 'the vault is never opened');
    });

    test('a seed outside the view has no backup status', () async {
      final metadata = _Metadata();

      final result = await ReadBackupStatusUsecase(
        metadata,
        _View.of({_visible}),
        const RecoverBullJournalFailure(),
      ).execute(VaultContext(fingerprint: _hidden, network: _network));

      final status = (result as Ok<BackupStatus, RecoverBullFailure>).value;
      expect(status.storedAt, isNull);
      expect(status.verifiedAt, isNull);
      expect(metadata.read, isEmpty);
    });

    test('a held seed reads its backup status', () async {
      final metadata = _Metadata();

      final result = await ReadBackupStatusUsecase(
        metadata,
        _View.of({_visible}),
        const RecoverBullJournalFailure(),
      ).execute(VaultContext(fingerprint: _visible, network: _network));

      expect(
        (result as Ok<BackupStatus, RecoverBullFailure>).value.storedAt,
        _storedAt,
      );
      expect(metadata.read, [_visible]);
    });

    test('an unreadable view fails the status instead of hiding it', () async {
      final result = await ReadBackupStatusUsecase(
        _Metadata(),
        _View.broken(),
        const RecoverBullJournalFailure(),
      ).execute(VaultContext(fingerprint: _visible, network: _network));

      expect(_failure(result), isA<VaultStorageFailure>());
    });

    test('a restore reports success only once the view holds the '
        'seed', () async {
      Future<VaultRecovery> restore(RecoverBullViewScope view) async =>
          switch (await RestoreVaultUsecase(
            _Vaults(restores: _visible),
            _Wallets(_visible),
            view,
          ).execute(
            vault: vault,
            key: key,
            network: _network,
            cancelled: () => false,
          )) {
            Ok(:final value) => value,
            Err(:final failure) => fail('restore failed: $failure'),
          };

      expect(await restore(_View.of({_visible})), isA<VaultRecovered>());
      final elsewhere = await restore(_View.of({}));
      expect(elsewhere, isA<VaultRecoveryNeedsWallets>());
      expect(
        (elsewhere as VaultRecoveryNeedsWallets).failure,
        isA<VaultWalletMissingFailure>(),
      );
      final unreadable = await restore(_View.broken());
      expect(
        (unreadable as VaultRecoveryNeedsWallets).failure,
        isA<VaultStorageFailure>(),
      );
    });
  });

  group('a view switch during a restore', () {
    test('after the import creates no wallet and reports nothing', () async {
      final view = _View.of({_visible});
      final wallets = _Wallets(_visible);

      final result =
          await RestoreVaultUsecase(
            _Vaults(
              restores: _visible,
              onRestore: () => view.switchTo(_View.of({_hidden})),
            ),
            wallets,
            view,
          ).execute(
            vault: vault,
            key: key,
            network: _network,
            cancelled: () => false,
          );

      expect(_failure(result), isA<VaultContextChangedFailure>());
      expect(wallets.restored, 0);
    });

    test('during wallet creation reports nothing about the import', () async {
      final view = _View.of({_visible});
      final wallets = _Wallets(
        _visible,
        onRestore: () => view.switchTo(_View.of({_visible})),
      );

      final result =
          await RestoreVaultUsecase(
            _Vaults(restores: _visible),
            wallets,
            view,
          ).execute(
            vault: vault,
            key: key,
            network: _network,
            cancelled: () => false,
          );

      expect(_failure(result), isA<VaultContextChangedFailure>());
    });

    test('during the last seed check never reports a recovery', () async {
      final view = _View.of({_visible});
      view.duringSeedCheck = () => view.switchTo(_View.of({_visible}));

      final result =
          await RestoreVaultUsecase(
            _Vaults(restores: _visible),
            _Wallets(_visible),
            view,
          ).execute(
            vault: vault,
            key: key,
            network: _network,
            cancelled: () => false,
          );

      expect(_failure(result), isA<VaultContextChangedFailure>());
    });

    test('a retry after a switch writes nothing and reports nothing', () async {
      final view = _View.of({_visible});
      final wallets = _FlakyWallets(() => true);
      final restore = RestoreVaultUsecase(
        _Vaults(restores: _visible),
        wallets,
        view,
      );
      final first = _recovery(
        await restore.execute(
          vault: vault,
          key: key,
          network: _network,
          cancelled: () => false,
        ),
      );
      view.switchTo(_View.of({_visible}));

      final retried = await restore.retryWallets(
        first as VaultRecoveryNeedsWallets,
      );

      expect(_failure(retried), isA<VaultContextChangedFailure>());
      expect(wallets.restored, 1, reason: 'only the first, pre-switch write');
    });

    test('a retry in the same view creates the wallets', () async {
      var fail = true;
      final restore = RestoreVaultUsecase(
        _Vaults(restores: _visible),
        _FlakyWallets(() => fail),
        _View.of({_visible}),
      );
      final first = _recovery(
        await restore.execute(
          vault: vault,
          key: key,
          network: _network,
          cancelled: () => false,
        ),
      );
      expect(first, isA<VaultRecoveryNeedsWallets>());

      fail = false;
      final retried = await restore.retryWallets(
        first as VaultRecoveryNeedsWallets,
      );

      expect(_recovery(retried), isA<VaultRecovered>());
    });
  });

  group('a view switch before delivery', () {
    test('drops a vault created for the previous view', () async {
      final view = _View.of({_visible});
      final result = await CreateVaultUsecase(
        _Vaults(during: () => view.switchTo(_View.of({_visible}))),
        _Wallets(_visible),
        view,
      ).execute();

      expect(_failure(result), isA<VaultContextChangedFailure>());
    });

    test('drops a vault test checked in the previous view', () async {
      final view = _View.of({_visible});
      final result = await TestVaultUsecase(
        _Vaults(during: () => view.switchTo(_View.of({_visible}))),
        _Wallets(_visible),
        view,
      ).execute(vault: vault, key: key);

      expect(_failure(result), isA<VaultContextChangedFailure>());
    });

    test('drops a backup status read for the previous view', () async {
      final view = _View.of({_visible});
      final result = await ReadBackupStatusUsecase(
        _Metadata(during: () => view.switchTo(_View.of({_visible}))),
        view,
        const RecoverBullJournalFailure(),
      ).execute(VaultContext(fingerprint: _visible, network: _network));

      expect(_failure(result), isA<VaultContextChangedFailure>());
    });

    test('drops a Drive listing read for the previous view', () async {
      final view = _View.whole();
      final result = await ListDriveVaultsUsecase(
        _Drive(during: () => view.switchTo(_View.of({_visible}))),
        view,
      ).execute();

      expect(_failure(result), isA<VaultContextChangedFailure>());
    });

    test('drops a Drive vault read for the previous view', () async {
      final view = _View.whole();
      final drive = _Drive(during: () => view.switchTo(_View.of({_visible})));
      final result = await ReadDriveVaultUsecase(drive, view).execute(file);

      expect(drive.calls, ['read']);
      expect(_failure(result), isA<VaultContextChangedFailure>());
    });

    test('never saves a Drive file read for the previous view', () async {
      final view = _View.whole();
      final files = _Files();
      final result = await ExportDriveVaultUsecase(
        files,
        _Drive(during: () => view.switchTo(_View.of({_visible}))),
        view,
      ).execute(file);

      expect(_failure(result), isA<VaultContextChangedFailure>());
      expect(files.saved, 0);
    });

    test('a Drive file read in a whole view is saved', () async {
      final files = _Files();
      final result = await ExportDriveVaultUsecase(
        files,
        _Drive(),
        _View.whole(),
      ).execute(file);

      expect(result, isA<Ok<void, RecoverBullFailure>>());
      expect(files.saved, 1);
    });
  });

  group('Google Drive in a view that does not hold every backup', () {
    test('listing is an ordinary unavailable state that never reaches '
        'Drive', () async {
      final drive = _Drive();

      final result = await ListDriveVaultsUsecase(
        drive,
        _View.of({_visible}),
      ).execute();

      expect(_failure(result), isA<RecoverBullUnexpectedFailure>());
      expect(drive.calls, isEmpty);
    });

    test('a listed file is not opened, exported or deleted', () async {
      final drive = _Drive();
      final view = _View.of({_visible});

      final read = await ReadDriveVaultUsecase(drive, view).execute(file);
      final exported = await ExportDriveVaultUsecase(
        _Files(),
        drive,
        view,
      ).execute(file);
      final deleted = await DeleteDriveVaultUsecase(drive, view).execute(file);

      expect(_failure(read), isA<RecoverBullUnexpectedFailure>());
      expect(_failure(exported), isA<RecoverBullUnexpectedFailure>());
      expect(_failure(deleted), isA<RecoverBullUnexpectedFailure>());
      expect(drive.calls, isEmpty, reason: 'no unknown vault is trashed');
    });

    test('an unreadable view refuses with its failure', () async {
      final drive = _Drive();

      final result = await DeleteDriveVaultUsecase(
        drive,
        _View.broken(),
      ).execute(file);

      expect(_failure(result), isA<VaultStorageFailure>());
      expect(drive.calls, isEmpty);
    });

    test('silent discovery does not run', () async {
      final drive = _Drive();

      final result = await DiscoverDriveBackupsUsecase(
        drive,
        _Vaults(),
        _Metadata(),
        _Monitoring(_reading()),
        _View.of({_visible}),
      ).execute();

      expect(result, isA<Ok<void, RecoverBullFailure>>());
      expect(drive.calls, isEmpty);
    });

    test('a view holding every backup reaches Drive as before', () async {
      final drive = _Drive();

      await ListDriveVaultsUsecase(drive, _View.whole()).execute();
      await DeleteDriveVaultUsecase(drive, _View.whole()).execute(file);

      expect(drive.calls, ['connect', 'list', 'trash']);
    });
  });

  group('monitoring in a view', () {
    test('shows only coverage and alerts of held seeds', () async {
      final monitoring = _Monitoring(_reading());

      final shown = await WatchBackupMonitoringUsecase(
        monitoring,
        _View.of({_visible}),
      ).execute().first;

      final value = (shown as Ok<BackupMonitoring, RecoverBullFailure>).value;
      expect(value.alerts.map((alert) => alert.acknowledgement), [1]);
      expect(
        value.unknown,
        isFalse,
        reason: 'the unknown vault belongs to another seed',
      );
    });

    test('a view holding no monitored seed has unknown coverage and no '
        'alert', () async {
      final shown = await WatchBackupMonitoringUsecase(
        _Monitoring(_reading()),
        _View.of({}),
      ).execute().first;

      final value = (shown as Ok<BackupMonitoring, RecoverBullFailure>).value;
      expect(value.alerts, isEmpty);
      expect(value.unknown, isTrue);
    });

    test('a view holding every backup shows every alert', () async {
      final shown = await WatchBackupMonitoringUsecase(
        _Monitoring(_reading()),
        _View.whole(),
      ).execute().first;

      final value = (shown as Ok<BackupMonitoring, RecoverBullFailure>).value;
      expect(value.alerts.map((alert) => alert.acknowledgement), [1, 2, 3]);
      expect(value.unknown, isTrue);
    });

    test('an unreadable view publishes a failure', () async {
      final shown = await WatchBackupMonitoringUsecase(
        _Monitoring(_reading()),
        _View.broken(),
      ).execute().first;

      expect(shown, isA<Err<BackupMonitoring, RecoverBullFailure>>());
    });

    test('an unreadable seed answer publishes a failure rather than '
        'hiding the seed', () async {
      final monitoring = _Monitoring(_reading());
      final view = _View.seedsUnreadable();

      final shown = await WatchBackupMonitoringUsecase(
        monitoring,
        view,
      ).execute().first;
      final dismissed = await AcknowledgeBackupAlertsUsecase(
        monitoring,
        view,
      ).execute(const [BackupAlert(1, BackupAlertKind.lockout)]);

      expect(
        (shown as Err<BackupMonitoring, RecoverBullFailure>).failure,
        isA<VaultStorageFailure>(),
      );
      expect(dismissed, isA<Err<void, RecoverBullFailure>>());
      expect(monitoring.acknowledged, isEmpty);
    });

    test('a view switch without any journal change re-projects the '
        'alerts', () async {
      final view = _View.of({_visible});
      final shown = <List<int>>[];
      final subscription =
          WatchBackupMonitoringUsecase(
            _Monitoring(_reading()),
            view,
          ).execute().listen(
            (result) => shown.add([
              for (final alert
                  in (result as Ok<BackupMonitoring, RecoverBullFailure>)
                      .value
                      .alerts)
                alert.acknowledgement,
            ]),
          );
      addTearDown(subscription.cancel);
      await pumpEventQueue();
      expect(shown, [
        [1],
      ]);

      view.switchTo(_View.of({_hidden}));
      await pumpEventQueue();

      expect(shown.last, [2]);
    });

    test('a view switch during one acknowledgement leaves the next alert '
        'pending', () async {
      final monitoring = _Monitoring(
        AttributedBackupMonitoring(
          coverageUnknown: false,
          vaults: [
            (owners: {_visible}, unknown: false),
          ],
          alerts: [
            for (final id in [1, 4])
              (
                owners: {_visible},
                alert: BackupAlert(id, BackupAlertKind.lockout),
              ),
          ],
        ),
      );
      final view = _View.of({_visible});
      monitoring.duringAcknowledgement = () =>
          view.switchTo(_View.of({_hidden}));

      final result = await AcknowledgeBackupAlertsUsecase(monitoring, view)
          .execute(const [
            BackupAlert(1, BackupAlertKind.lockout),
            BackupAlert(4, BackupAlertKind.lockout),
          ]);

      expect(_failure(result), isA<VaultContextChangedFailure>());
      expect(monitoring.acknowledged, [1]);
    });

    test('dismissing never acknowledges an alert the view does not '
        'show', () async {
      final monitoring = _Monitoring(_reading());

      final result =
          await AcknowledgeBackupAlertsUsecase(
            monitoring,
            _View.of({_visible}),
          ).execute(const [
            BackupAlert(1, BackupAlertKind.lockout),
            BackupAlert(2, BackupAlertKind.lockout),
            BackupAlert(3, BackupAlertKind.lockout),
          ]);

      expect(result, isA<Ok<void, RecoverBullFailure>>());
      expect(monitoring.acknowledged, [1]);
    });
  });
}

const _network = BitcoinNetwork.mainnet;
final _storedAt = DateTime.utc(2026, 2);

/// Alert 1 names the visible seed, alert 2 the hidden one and alert 3 a vault
/// only discovered on Drive; the hidden seed's vault has unknown coverage.
AttributedBackupMonitoring _reading() => AttributedBackupMonitoring(
  coverageUnknown: false,
  vaults: [
    (owners: {_visible}, unknown: false),
    (owners: {_hidden}, unknown: true),
    (owners: const {}, unknown: false),
  ],
  alerts: [
    (owners: {_visible}, alert: const BackupAlert(1, BackupAlertKind.lockout)),
    (owners: {_hidden}, alert: const BackupAlert(2, BackupAlertKind.lockout)),
    (owners: const {}, alert: const BackupAlert(3, BackupAlertKind.lockout)),
  ],
);

VaultRecovery _recovery(Result<VaultRecovery, RecoverBullFailure> result) =>
    switch (result) {
      Ok(:final value) => value,
      Err(:final failure) => fail('expected a recovery, got $failure'),
    };

RecoverBullFailure _failure<T>(Result<T, RecoverBullFailure> result) =>
    switch (result) {
      Ok() => fail('expected a failure'),
      Err(:final failure) => failure,
    };

/// A session showing this view until [switchTo] opens another one.
final class _View implements RecoverBullViewScope, RecoverBullView {
  final Set<Fingerprint>? _held;
  final bool _broken;
  final bool _seedsBroken;
  void Function()? duringSeedCheck;
  final _switches = StreamController<void>.broadcast();
  _View? _next;

  _View.of(Set<Fingerprint> held)
    : _held = held,
      _broken = false,
      _seedsBroken = false;
  _View.whole() : _held = null, _broken = false, _seedsBroken = false;
  _View.broken() : _held = const {}, _broken = true, _seedsBroken = true;

  /// Knows it does not hold every backup, but cannot read which seeds it
  /// holds.
  _View.seedsUnreadable()
    : _held = const {},
      _broken = false,
      _seedsBroken = true;

  void switchTo(_View next) {
    _next = next;
    _switches.add(null);
  }

  @override
  Future<Result<RecoverBullView, RecoverBullFailure>> current() async =>
      Ok(_next ?? this);

  @override
  Stream<void> get changes => _switches.stream;

  @override
  bool get isCurrent => _next == null;

  @override
  Future<Result<bool, RecoverBullFailure>> holdsSeed(
    Fingerprint fingerprint,
  ) async {
    duringSeedCheck?.call();
    return _seedsBroken
        ? const Err(VaultStorageFailure())
        : Ok(_held?.contains(fingerprint) ?? true);
  }

  @override
  Future<Result<bool, RecoverBullFailure>> holdsWholeInstallation() async =>
      _broken ? const Err(VaultStorageFailure()) : Ok(_held == null);
}

final class _Wallets implements RecoverBullWalletPort {
  final Fingerprint _default;
  final void Function()? onRestore;
  var restored = 0;
  _Wallets(this._default, {this.onRestore});

  @override
  Future<Result<VaultContext?, RecoverBullFailure>> currentDefault() async =>
      Ok(VaultContext(fingerprint: _default, network: _network));

  @override
  Future<Result<VaultContext, RecoverBullFailure>> restoreDefaults(
    VaultContext requested,
    RecoverBullView view,
  ) async {
    restored++;
    onRestore?.call();
    return Ok(requested);
  }
}

final class _Vaults extends Fake implements VaultRepository {
  final Fingerprint? restores;
  final void Function()? onRestore;

  /// Runs while a vault is being created or inspected.
  final void Function()? during;
  final created = <Fingerprint>[];
  var inspected = 0;

  _Vaults({this.restores, this.onRestore, this.during});

  @override
  Future<Result<VaultBackup, RecoverBullFailure>> create(
    VaultContext context,
  ) async {
    created.add(context.fingerprint);
    during?.call();
    return const Err(VaultInvalidFailure());
  }

  @override
  Future<Result<Fingerprint, RecoverBullFailure>> fingerprint(
    EncryptedVault vault,
    VaultKey key, {
    String passphrase = '',
  }) async {
    inspected++;
    during?.call();
    return Ok(_visible);
  }

  @override
  Future<Result<Fingerprint, RecoverBullFailure>> restore(
    EncryptedVault vault,
    VaultKey key, {
    String passphrase = '',
    bool allowUnverified = false,
  }) async {
    final fingerprint = restores;
    if (fingerprint == null) return const Err(VaultInvalidFailure());
    onRestore?.call();
    return Ok(fingerprint);
  }
}

final class _Metadata extends Fake implements BackupMetadataRepository {
  final void Function()? during;
  final read = <Fingerprint>[];

  _Metadata({this.during});

  @override
  Future<Result<BackupStatus, RecoverBullFailure>> status(
    VaultContext context,
  ) async {
    read.add(context.fingerprint);
    during?.call();
    return Ok(BackupStatus(storedAt: _storedAt));
  }
}

final class _Monitoring extends Fake implements AttemptMonitoringRepository {
  final AttributedBackupMonitoring _current;
  final acknowledged = <int>[];

  /// Runs while an alert is being acknowledged.
  void Function()? duringAcknowledgement;

  /// Publishes one reading, then no journal change ever happens.
  final _journal =
      StreamController<
        Result<AttributedBackupMonitoring, RecoverBullFailure>
      >();

  _Monitoring(this._current);

  @override
  Stream<Result<AttributedBackupMonitoring, RecoverBullFailure>> watchStatus() {
    _journal.add(Ok(_current));
    return _journal.stream;
  }

  @override
  Future<Result<AttributedBackupMonitoring, RecoverBullFailure>>
  status() async => Ok(_current);

  @override
  Future<Result<void, RecoverBullFailure>> acknowledge(
    int acknowledgement,
  ) async {
    acknowledged.add(acknowledgement);
    duringAcknowledgement?.call();
    return const Ok(null);
  }
}

final class _Drive extends Fake implements GoogleDriveRepository {
  final void Function()? during;
  final calls = <String>[];

  _Drive({this.during});

  @override
  Future<T> withDiscoverySession<T>(
    Future<T> Function(GoogleDriveDiscoverySession? session) action,
  ) {
    calls.add('discover');
    return action(null);
  }

  @override
  Future<Result<Null, RecoverBullFailure>> connect() async {
    calls.add('connect');
    return const Ok(null);
  }

  @override
  Future<Result<List<DriveFileMetadata>, RecoverBullFailure>>
  fetchAllMetadata() async {
    calls.add('list');
    during?.call();
    return const Ok([]);
  }

  @override
  Future<Result<EncryptedVault, RecoverBullFailure>> fetchVault(
    DriveFileMetadata file,
  ) async {
    calls.add('read');
    during?.call();
    return const Err(VaultInvalidFailure());
  }

  @override
  Future<Result<String, RecoverBullFailure>> fetchRawFile(
    DriveFileMetadata file,
  ) async {
    calls.add('export');
    during?.call();
    return const Ok('{}');
  }

  @override
  Future<Result<Null, RecoverBullFailure>> trash(DriveFileMetadata file) async {
    calls.add('trash');
    return const Ok(null);
  }
}

final class _Files extends Fake implements FileSystem {
  var saved = 0;

  @override
  Future<Result<bool, FileSystemFailure>> save({
    required String filename,
    required Uint8List bytes,
    String mimeType = 'application/octet-stream',
  }) async {
    saved++;
    return const Ok(true);
  }
}

/// Fails to create wallets while [failing] says so.
final class _FlakyWallets implements RecoverBullWalletPort {
  final bool Function() failing;
  var restored = 0;
  _FlakyWallets(this.failing);

  @override
  Future<Result<VaultContext?, RecoverBullFailure>> currentDefault() async =>
      const Ok(null);

  @override
  Future<Result<VaultContext, RecoverBullFailure>> restoreDefaults(
    VaultContext requested,
    RecoverBullView view,
  ) async {
    restored++;
    return failing() ? const Err(VaultStorageFailure()) : Ok(requested);
  }
}
