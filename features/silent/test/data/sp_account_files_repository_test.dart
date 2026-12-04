import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:preferences/preferences.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/data/datasources/sp_account_files_datasource.dart';
import 'package:silent/src/data/sp_account_files_repository.dart';
import 'package:silent/src/data/sp_storage_names.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/sp_session_guard.dart';
import 'package:silent/src/domain/usecases/create_sp_wallet_usecase.dart';
import 'package:silent/src/domain/usecases/revoke_sp_wallet_usecase.dart';
import 'package:silent/src/domain/usecases/scan_sp_wallet_usecase.dart';
import 'package:silent/src/domain/usecases/ensure_sp_session_usecase.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../sp_fakes.dart';

// Filesystem-level tests for the on-disk account lifecycle. Each method here is
// a single file operation; the order a revoke or a recreate runs them in is the
// use case's business and is covered by RevokeSpWalletUsecase's own test.
final _owner = Fingerprint('73c5da0a');
final _other = Fingerprint('0badc0de');

class _MockPreferences extends Mock implements Preferences {}

// Run the real rename and listing, but stop recursive deletion at the point
// where the ownership record is gone and account data still remains.
class _InterruptedDeleteDirectory implements Directory {
  final Directory _directory;

  _InterruptedDeleteDirectory(this._directory);

  @override
  String get path => _directory.path;

  @override
  Directory get parent => _directory.parent;

  @override
  Future<bool> exists() => _directory.exists();

  @override
  Future<Directory> rename(String newPath) async =>
      _InterruptedDeleteDirectory(await _directory.rename(newPath));

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => _directory
      .list(recursive: recursive, followLinks: followLinks)
      .map(
        (entry) =>
            entry is Directory ? _InterruptedDeleteDirectory(entry) : entry,
      );

  @override
  Future<Directory> delete({bool recursive = false}) async {
    expect(recursive, isTrue);
    await File('$path/${SpStorageNames.ownerFile}').delete();
    throw FileSystemException('Interrupted backup deletion', path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory tempDir;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('sp_files_test_');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          return tempDir.path;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {
        // best-effort; some tests intentionally leave locked state
      }
    }
  });

  SpAccountFilesRepository makeRepo() =>
      SpAccountFilesRepository(files: SpAccountFilesDatasource());

  Directory accountDirOf() =>
      Directory('${tempDir.path}/${SpStorageNames.accountName}');
  File sentinelOf() =>
      File('${accountDirOf().path}/${SpStorageNames.revokedSentinelFile}');
  // A backup dir as the datasource names them: the account name, the suffix,
  // then the microsecond stamp that orders them.
  Directory backupDirOf(int stamp) =>
      Directory('${tempDir.path}/${SpStorageNames.accountName}.backup-$stamp');

  group('accountDirExists', () {
    test('false before the dir is created, true after', () async {
      final repo = makeRepo();
      expect(
        (await repo.accountDirExists() as Ok<bool, SilentFailure>).value,
        isFalse,
      );

      accountDirOf().createSync();

      expect(
        (await repo.accountDirExists() as Ok<bool, SilentFailure>).value,
        isTrue,
      );
    });
  });

  group('hasRevokedSentinel', () {
    test('false when no account dir', () async {
      expect(
        (await makeRepo().hasRevokedSentinel() as Ok<bool, SilentFailure>)
            .value,
        isFalse,
      );
    });

    test('true when the sentinel file is present', () async {
      accountDirOf().createSync();
      sentinelOf().writeAsStringSync('revoked');

      expect(
        (await makeRepo().hasRevokedSentinel() as Ok<bool, SilentFailure>)
            .value,
        isTrue,
      );
    });
  });

  group('writeRevokedSentinel', () {
    test('writes the sentinel into the account dir', () async {
      accountDirOf().createSync();

      expect(
        await makeRepo().writeRevokedSentinel(),
        isA<Ok<void, SilentFailure>>(),
      );
      expect(sentinelOf().existsSync(), isTrue);
    });

    test('skipIfPresent leaves an existing sentinel untouched', () async {
      accountDirOf().createSync();
      sentinelOf().writeAsStringSync('original');

      await makeRepo().writeRevokedSentinel(skipIfPresent: true);

      expect(
        sentinelOf().readAsStringSync(),
        'original',
        reason: 'the partial-delete recovery must not rewrite the sentinel',
      );
    });
  });

  group('deleteAccountDir', () {
    test('deletes the account dir and everything under it', () async {
      final accountDir = accountDirOf()..createSync();
      File('${accountDir.path}/account.sqlite').writeAsStringSync('db');
      sentinelOf().writeAsStringSync('revoked');

      expect(
        await makeRepo().deleteAccountDir(),
        isA<Ok<void, SilentFailure>>(),
      );
      expect(accountDir.existsSync(), isFalse);
    });

    test('is a no-op when the dir is absent', () async {
      expect(
        await makeRepo().deleteAccountDir(),
        isA<Ok<void, SilentFailure>>(),
      );
      expect(accountDirOf().existsSync(), isFalse);
    });
  });

  group('backup / restore / discard', () {
    test('backupAccountDir moves the dir aside; restoreAccountDir brings it '
        'back', () async {
      final accountDir = accountDirOf()..createSync();
      File('${accountDir.path}/account.sqlite').writeAsStringSync('old');

      final repo = makeRepo();
      expect(
        (await repo.backupAccountDir(
          owner: _owner,
        ) as Ok<bool, SilentFailure>).value,
        isTrue,
      );
      expect(accountDir.existsSync(), isFalse);

      expect(
        (await repo.restoreAccountDir() as Ok<bool, SilentFailure>).value,
        isTrue,
      );
      expect(accountDir.existsSync(), isTrue);
      expect(
        File('${accountDir.path}/account.sqlite').readAsStringSync(),
        'old',
      );
    });

    test(
      'backupAccountDir returns false with no dir; restore then no-ops',
      () async {
        final repo = makeRepo();
        expect(
          (await repo.backupAccountDir(
            owner: _owner,
          ) as Ok<bool, SilentFailure>).value,
          isFalse,
        );
        expect(
          (await repo.restoreAccountDir() as Ok<bool, SilentFailure>).value,
          isFalse,
        );
      },
    );

    test(
      'restoreAccountDir deletes a partial new dir before restoring backup',
      () async {
        final accountDir = accountDirOf()..createSync();
        File('${accountDir.path}/account.sqlite').writeAsStringSync('old');

        final repo = makeRepo();
        await repo.backupAccountDir(owner: _owner);
        // A partial recreate left a fresh dir behind.
        accountDirOf().createSync();
        File('${accountDirOf().path}/partial').writeAsStringSync('junk');

        expect(
          (await repo.restoreAccountDir() as Ok<bool, SilentFailure>).value,
          isTrue,
        );
        expect(
          File('${accountDir.path}/account.sqlite').readAsStringSync(),
          'old',
        );
        expect(File('${accountDir.path}/partial').existsSync(), isFalse);
      },
    );

    test('discardBackup removes the backup dir', () async {
      accountDirOf().createSync();
      final repo = makeRepo();
      await repo.backupAccountDir(owner: _owner);

      expect(await repo.discardBackup(), isA<Ok<void, SilentFailure>>());

      final backups = tempDir
          .listSync()
          .whereType<Directory>()
          .where((d) => d.path.contains('.backup-'))
          .toList();
      expect(backups, isEmpty);
    });
  });

  for (final discard in [true, false]) {
    final operation = discard
        ? 'discard after recreate'
        : 'drop during adoption';
    test('an interrupted $operation allows revoke followed by setup', () async {
      final repo = makeRepo();
      final accountDir = accountDirOf();
      if (discard) {
        accountDir.createSync();
        File('${accountDir.path}/account.sqlite').writeAsStringSync('old');
      } else {
        final older = backupDirOf(1)..createSync();
        File('${older.path}/.owner').writeAsStringSync(_owner.hex);
        File('${older.path}/account.sqlite').writeAsStringSync('old');
        final newest = backupDirOf(2)..createSync();
        File('${newest.path}/.owner').writeAsStringSync(_owner.hex);
      }
      final filesystemZone = Zone.current;
      final interrupted = await IOOverrides.runZoned(
        () async {
          if (discard) {
            expect(await repo.backupAccountDir(owner: _owner), isA<Ok>());
            accountDir.createSync();
            return repo.discardBackup();
          }
          return repo.adoptNewestBackup(owner: _owner);
        },
        createDirectory: (path) => _InterruptedDeleteDirectory(
          filesystemZone.run(() => Directory(path)),
        ),
      );
      expect(interrupted, isA<Err>());
      final residue = tempDir.listSync().whereType<Directory>().singleWhere(
        (dir) =>
            dir.path.startsWith('${accountDir.path}.backup-') ||
            dir.path.startsWith('${accountDir.path}.deleting-'),
      );
      expect(
        File('${residue.path}/.owner').existsSync(),
        isFalse,
        reason: '${(interrupted as Err).failure}',
      );
      expect(File('${residue.path}/account.sqlite').readAsStringSync(), 'old');

      final files = makeRepo();
      final configs = FakeSpBackendConfigRepository();
      const network = BitcoinNetwork.testnet;
      expect(
        await configs.saveOwned(spBackendConfig(network: network), _owner),
        isA<Ok>(),
      );
      final account = FakeSpAccountRepository(hasSessionValue: false);
      addTearDown(account.disposeStreams);
      final instances = resolveSpInstances(configs);
      final guard = SpSessionGuard();
      final revoke = RevokeSpWalletUsecase(
        repository: account,
        files: files,
        configRepository: configs,
        instances: instances,
        guard: guard,
      );
      expect(await revoke.execute(), isA<Ok>());
      expect(accountDirOf().existsSync(), isFalse);

      final preferences = _MockPreferences();
      when(() => preferences.fetch()).thenAnswer(
        (_) async => const Ok(
          SettingsEntity(
            environment: Environment.testnet,
            bitcoinUnit: BitcoinUnit.sats,
            currencyCode: 'USD',
            isSuperuser: true,
            isDevModeEnabled: true,
          ),
        ),
      );
      final secrets = MockGetSpSecretUsecase();
      final secret = await spSecret();
      when(() => secrets.execute(network)).thenAnswer((_) async => Ok(secret));
      final create = CreateSpWalletUsecase(
        getSpSecretUsecase: secrets,
        settingsRepository: preferences,
        repository: account,
        files: files,
        configRepository: configs,
        instances: instances,
        scanSpWalletUsecase: ScanSpWalletUsecase(
          getSpFeatureGateUsecase: FakeSpFeatureGateUsecase(),
          repository: account,
        ),
        guard: guard,
      );
      expect(
        await create.execute(
          network: network,
          blindbitUrl: 'http://blindbit.example',
          electrumUrl: 'tcp://electrum.example:50001',
          scanFromNow: false,
        ),
        isA<Ok>(),
      );
      expect(account.createCount, 1);
      expect(residue.existsSync(), isFalse);
    });
  }

  group('deleteOrphanBackups', () {
    test('sweeps every backup of the revoked owner so no copy stays', () async {
      final first = backupDirOf(1)..createSync();
      File('${first.path}/.owner').writeAsStringSync(_owner.hex);
      final second = backupDirOf(2)..createSync();
      File('${second.path}/.owner').writeAsStringSync(_owner.hex);

      expect(
        await makeRepo().deleteOrphanBackups(owner: _owner),
        isA<Ok<void, SilentFailure>>(),
      );
      expect(first.existsSync(), isFalse);
      expect(second.existsSync(), isFalse);
    });

    test('keeps backups of another seed and unrecorded backups', () async {
      final theirs = backupDirOf(1)..createSync();
      File('${theirs.path}/.owner').writeAsStringSync(_other.hex);
      final unknown = backupDirOf(2)..createSync();
      final data = File('${unknown.path}/account.sqlite')
        ..writeAsStringSync('legacy data');
      final repo = makeRepo();

      expect(await repo.deleteOrphanBackups(owner: _owner), isA<Ok>());

      expect(theirs.existsSync(), isTrue);
      expect(unknown.existsSync(), isTrue);
      expect(data.readAsStringSync(), 'legacy data');
      expect((await repo.hasBackups(owner: _owner) as Ok).value, isFalse);
      expect((await repo.hasBackups() as Ok).value, isTrue);
    });

    test('a delete killed after the owner record went still names its owner', () async {
      // What a kill mid-delete leaves: the tombstone, its .owner already gone,
      // part of the wallet still there.
      final root = accountDirOf().parent.path;
      final killed = Directory('$root/sp.deleting-${_owner.hex}-1')
        ..createSync(recursive: true);
      File('${killed.path}/account.sqlite').writeAsStringSync('left');
      final theirs = Directory('$root/sp.deleting-${_other.hex}-2')
        ..createSync(recursive: true);
      final repo = makeRepo();

      expect((await repo.hasBackups(owner: _owner) as Ok).value, isTrue);
      expect((await repo.hasBackups() as Ok).value, isTrue);

      await repo.deleteOrphanBackups(owner: _owner);

      expect(killed.existsSync(), isFalse);
      expect(theirs.existsSync(), isTrue);
      expect((await repo.hasBackups(owner: _owner) as Ok).value, isFalse);
      expect(
        (await repo.adoptNewestBackup(owner: _owner) as Ok).value,
        isFalse,
        reason: 'a tombstone is never reopened',
      );
    });

    test('a finished delete leaves neither backup nor tombstone', () async {
      final backup = backupDirOf(1)..createSync();
      File('${backup.path}/account.sqlite').writeAsStringSync('mine');
      File('${backup.path}/.owner').writeAsStringSync(_owner.hex);
      final repo = makeRepo();

      await repo.deleteOrphanBackups(owner: _owner);

      expect(backup.existsSync(), isFalse);
      expect((await repo.hasBackups() as Ok).value, isFalse);
    });
  });

  for (final residue in ['sp.backup-1', 'sp.deleting-${testSpOwner.hex}-1']) {
    test('opening with only $residue on disk refuses to create', () async {
      final backup = Directory('${tempDir.path}/$residue')..createSync();
      final data = File('${backup.path}/account.sqlite')
        ..writeAsStringSync('existing data');
      final configs = FakeSpBackendConfigRepository();
      expect(
        await configs.saveOwned(spBackendConfig(), testSpOwner),
        isA<Ok>(),
      );
      final account = FakeSpAccountRepository(hasSessionValue: false);
      addTearDown(account.disposeStreams);
      final secrets = MockGetSpSecretUsecase();
      final secret = await spSecret();
      when(() => secrets.execute(BitcoinNetwork.regtest))
          .thenAnswer((_) async => Ok(secret));
      final usecase = EnsureSpSessionUsecase(
        getSpFeatureGateUsecase: FakeSpFeatureGateUsecase(),
        repository: account,
        files: makeRepo(),
        instances: resolveSpInstances(configs),
        getSpSecretUsecase: secrets,
      );

      final result = await usecase.execute();

      expect(
        result,
        isA<Err>().having((r) => r.failure, 'failure', isA<SilentUnexpected>()),
      );
      expect(account.createCount, 0);
      expect(accountDirOf().existsSync(), isFalse);
      expect(data.readAsStringSync(), 'existing data');
    });
  }

  group('adoptNewestBackup', () {
    test('restores the newest backup and drops the older ones', () async {
      final older = backupDirOf(1)..createSync();
      File('${older.path}/account.sqlite').writeAsStringSync('older');
      File('${older.path}/.owner').writeAsStringSync(_owner.hex);
      final newest = backupDirOf(2)..createSync();
      File('${newest.path}/account.sqlite').writeAsStringSync('newest');
      File('${newest.path}/.owner').writeAsStringSync(_owner.hex);

      final adopted = await makeRepo().adoptNewestBackup(owner: _owner);

      expect((adopted as Ok<bool, SilentFailure>).value, isTrue);
      expect(
        File('${accountDirOf().path}/account.sqlite').readAsStringSync(),
        'newest',
      );
      expect(older.existsSync(), isFalse);
      expect(newest.existsSync(), isFalse);
    });

    test('does nothing when the account dir is still there', () async {
      accountDirOf().createSync();
      File('${accountDirOf().path}/account.sqlite').writeAsStringSync('live');
      final backup = backupDirOf(1)..createSync();
      File('${backup.path}/account.sqlite').writeAsStringSync('stale');

      final adopted = await makeRepo().adoptNewestBackup(owner: _owner);

      expect((adopted as Ok<bool, SilentFailure>).value, isFalse);
      expect(
        File('${accountDirOf().path}/account.sqlite').readAsStringSync(),
        'live',
        reason: 'a live account dir must never be overwritten by a backup',
      );
      expect(backup.existsSync(), isTrue);
    });

    test('does nothing when there is no backup at all', () async {
      final adopted = await makeRepo().adoptNewestBackup(owner: _owner);

      expect((adopted as Ok<bool, SilentFailure>).value, isFalse);
      expect(accountDirOf().existsSync(), isFalse);
    });

    test('never reopens or drops a backup recorded for another seed', () async {
      final older = backupDirOf(1)..createSync();
      final newest = backupDirOf(2)..createSync();
      File('${newest.path}/account.sqlite').writeAsStringSync('theirs');
      File('${newest.path}/.owner').writeAsStringSync(_other.hex);

      final adopted = await makeRepo().adoptNewestBackup(owner: _owner);

      expect((adopted as Ok<bool, SilentFailure>).value, isFalse);
      expect(accountDirOf().existsSync(), isFalse);
      expect(older.existsSync(), isTrue);
      expect(newest.existsSync(), isTrue);
    });

    test('adopts its own backup and keeps every other one', () async {
      final mine = backupDirOf(1)..createSync();
      File('${mine.path}/account.sqlite').writeAsStringSync('mine');
      File('${mine.path}/.owner').writeAsStringSync(_owner.hex);
      final theirs = backupDirOf(2)..createSync();
      File('${theirs.path}/.owner').writeAsStringSync(_other.hex);
      final unknown = backupDirOf(3)..createSync();

      final adopted = await makeRepo().adoptNewestBackup(owner: _owner);

      expect((adopted as Ok<bool, SilentFailure>).value, isTrue);
      expect(
        File('${accountDirOf().path}/account.sqlite').readAsStringSync(),
        'mine',
      );
      expect(theirs.existsSync(), isTrue);
      expect(unknown.existsSync(), isTrue);
    });

    test('restores the owner backup past an invalid owner marker', () async {
      final mine = backupDirOf(1)..createSync();
      File('${mine.path}/account.sqlite').writeAsStringSync('mine');
      File('${mine.path}/.owner').writeAsStringSync(_owner.hex);
      final unknown = backupDirOf(2)..createSync();
      final unknownData = File('${unknown.path}/account.sqlite')
        ..writeAsStringSync('unknown');
      final unknownMarker = File('${unknown.path}/.owner')
        ..writeAsBytesSync([0xff]);

      final adopted = await makeRepo().adoptNewestBackup(owner: _owner);

      expect(adopted, isA<Ok<bool, SilentFailure>>());
      expect((adopted as Ok<bool, SilentFailure>).value, isTrue);
      expect(
        File('${accountDirOf().path}/account.sqlite').readAsStringSync(),
        'mine',
      );
      expect(mine.existsSync(), isFalse);
      expect(unknownData.readAsStringSync(), 'unknown');
      expect(unknownMarker.readAsBytesSync(), [0xff]);
    });

    test(
      'restores the older backup past a BOM-prefixed owner marker',
      () async {
        final older = backupDirOf(1)..createSync();
        File('${older.path}/account.sqlite').writeAsStringSync('older');
        File('${older.path}/.owner').writeAsStringSync(_owner.hex);
        final newer = backupDirOf(2)..createSync();
        final newerData = File('${newer.path}/account.sqlite')
          ..writeAsStringSync('newer');
        final markerBytes = [0xef, 0xbb, 0xbf, ...utf8.encode(_owner.hex)];
        final newerMarker = File('${newer.path}/.owner')
          ..writeAsBytesSync(markerBytes);

        final adopted = await makeRepo().adoptNewestBackup(owner: _owner);

        expect((adopted as Ok<bool, SilentFailure>).value, isTrue);
        expect(
          File('${accountDirOf().path}/account.sqlite').readAsStringSync(),
          'older',
        );
        expect(older.existsSync(), isFalse);
        expect(newerData.readAsStringSync(), 'newer');
        expect(newerMarker.readAsBytesSync(), markerBytes);
      },
    );

    test('never reopens a backup without a recorded owner', () async {
      final backup = backupDirOf(1)..createSync();

      final adopted = await makeRepo().adoptNewestBackup(owner: _owner);

      expect((adopted as Ok<bool, SilentFailure>).value, isFalse);
      expect(backup.existsSync(), isTrue);
      expect(accountDirOf().existsSync(), isFalse);
    });

    test('a backup records its owner so it can be adopted again', () async {
      accountDirOf().createSync();
      final repo = makeRepo();

      await repo.backupAccountDir(owner: _owner);
      final adopted = await makeRepo().adoptNewestBackup(owner: _owner);

      expect((adopted as Ok<bool, SilentFailure>).value, isTrue);
      expect(accountDirOf().existsSync(), isTrue);
    });
  });
}
