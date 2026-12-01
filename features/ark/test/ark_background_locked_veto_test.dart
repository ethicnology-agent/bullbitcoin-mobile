import 'dart:io';
import 'dart:ui';

import 'package:ark/ark.dart';
import 'package:ark/ark_setup.dart' show ArkUnlimitedStageBudget;
import 'package:bull_ark/src/ark_background_setup.dart'
    show BackgroundExitObserver, backgroundExitVeto, openBackgroundReminders;
import 'package:bull_ark/src/ark_foreground_host.dart' show ArkForegroundHost;
import 'package:bull_ark/src/data/sqlite_ark_reminder_repository.dart';
import 'package:bull_ark/src/domain/usecases/update_ark_expiry_warning_usecase.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:legacy_storage/coordination.dart';
import 'package:legacy_storage/legacy_storage.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/migration.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';

import 'ark_background_reminder_veto_test.dart' show Gateway;
import 'ark_durable_stores_test.dart' show value;
import 'ark_expiry_warning_test.dart' show observed, vtxo;
import 'ark_operations_test.dart' show account;

final class _Verified implements InventoryBackupVerification {
  @override
  Future<Result<BackupProof, SecretFailure>> verify(
    Fingerprint secret, {
    ({String walletId, bool regtest})? replacingWallet,
  }) async => const Ok(BackupProof.verified);
}

/// M5 in the Ark task: with multiple views supported and any credential, the
/// locked task posts no exit notice and re-arms no reminder.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('exit notices', () {
    late Directory directory;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('ark-exit-veto-');
    });
    tearDown(() => directory.deleteSync(recursive: true));

    BackgroundExitObserver observer(Gateway gateway, {required bool vetoed}) =>
        BackgroundExitObserver(
          documents: directory.path,
          directory: '${directory.path}/ark',
          locale: const Locale('en'),
          notifications: gateway,
          budget: const ArkUnlimitedStageBudget(),
          vetoed: () async => vetoed,
        );

    final outcome = ArkPassOutcome(
      snapshot: observed(vtxos: [vtxo('v', 800)]),
      completedStages: {ArkStage.vtxos},
    );

    test('under the veto nothing is opened and nothing is posted', () async {
      final gateway = Gateway();
      final exits = observer(gateway, vetoed: true);
      addTearDown(exits.close);

      await exits.observe(outcome);

      expect(exits.failed, isFalse);
      expect(gateway.actions, isEmpty);
      expect(
        directory.listSync(),
        isEmpty,
        reason: 'no notification store or exit ledger is opened',
      );
    });

    test('without the veto the observer opens its notification store as '
        'before', () async {
      final gateway = Gateway();
      final exits = observer(gateway, vetoed: false);
      addTearDown(exits.close);

      // The background never creates the payment store, so reaching for it
      // fails here: the producer was asked for.
      await expectLater(exits.observe(outcome), throwsFormatException);
      expect(exits.failed, isTrue);
    });
  });

  group('exit notices already shown', () {
    late Directory directory;
    late String store;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('ark-exit-withdraw-');
      Directory('${directory.path}/ark').createSync();
      store = '${directory.path}/ark/exit-notices.sqlite';
      final db = sqlite3.open(store);
      db.execute(
        'CREATE TABLE exit_notices (account TEXT NOT NULL, group_id TEXT NOT NULL, platform_id INTEGER NOT NULL UNIQUE, members TEXT NOT NULL, state TEXT NOT NULL, PRIMARY KEY(account, group_id))',
      );
      db.userVersion = 1;
      db.execute(
        "INSERT INTO exit_notices VALUES (?, 'shown-group', 41, '[\"v\"]', 'shown')",
        [account().canonical],
      );
      db.execute(
        "INSERT INTO exit_notices VALUES (?, 'gone-group', 42, '[\"w\"]', 'cancelled')",
        [account().canonical],
      );
      db.close();
      File('$store.initialized').writeAsStringSync('ark-exit-notices:1\n');
    });
    tearDown(() => directory.deleteSync(recursive: true));

    BackgroundExitObserver observer(Gateway gateway, {required bool vetoed}) =>
        BackgroundExitObserver(
          documents: directory.path,
          directory: '${directory.path}/ark',
          locale: const Locale('en'),
          notifications: gateway,
          budget: const ArkUnlimitedStageBudget(),
          vetoed: () async => vetoed,
        );

    String state(String group) {
      final db = sqlite3.open(store);
      try {
        return db.select('SELECT state FROM exit_notices WHERE group_id = ?', [
              group,
            ]).single['state']
            as String;
      } finally {
        db.close();
      }
    }

    test('under the veto a notice shown before the PIN is withdrawn, and '
        'nothing new is posted', () async {
      final gateway = Gateway();
      final exits = observer(gateway, vetoed: true);
      addTearDown(exits.close);

      expect(await exits.withdrawIfVetoed(), isTrue);

      expect(exits.failed, isFalse);
      expect(gateway.actions, ['cancel:41']);
      expect(state('shown-group'), 'pending');
      expect(state('gone-group'), 'cancelled');
    });

    test(
      'an admitted claim under the veto withdraws and posts nothing',
      () async {
        final gateway = Gateway();
        final exits = observer(gateway, vetoed: true);
        addTearDown(exits.close);

        await exits.claimAdmitted(
          account(),
          ArkOperation(
            id: 'claim',
            kind: ArkOperationKind.claim,
            status: ArkOperationStatus.outcomeUnknown,
            chainSource: Uri.parse('http://chain.regtest'),
            configGeneration: 1,
            actualIds: const ['v'],
            skippedIds: const [],
          ),
        );

        expect(exits.failed, isFalse);
        expect(gateway.actions, ['cancel:41']);
        expect(
          gateway.actions.where((action) => action.startsWith('schedule:')),
          isEmpty,
        );
      },
    );

    test('without the veto nothing is withdrawn', () async {
      final gateway = Gateway();
      final exits = observer(gateway, vetoed: false);
      addTearDown(exits.close);

      expect(await exits.withdrawIfVetoed(), isFalse);
      expect(gateway.actions, isEmpty);
      expect(state('shown-group'), 'shown');
    });
  });

  group('reminders', () {
    late Directory directory;
    late RuntimeAdmission admission;
    late File file;
    late SecretsInventory inventory;
    late ArkBackgroundAccess access;
    late ArkAccountId owner;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('ark-locked-veto-');
      FakeSecureStoragePlatform().install();
      file = File('${directory.path}/secrets.sqlite');
      final gate = NativeFileGate(File('${directory.path}/gate'));
      final exclusive = await gate.acquire(
        exclusive: true,
        timeout: Duration.zero,
      ) as ExclusiveAdmission;
      try {
        final prepared = await SecretsImport(file: file)
            .prepare(exclusive, OwnerOrigin.fresh);
        final opened =
            (prepared as Ok<PreparedOwner, LegacyImportFailure>).value;
        expect(await opened.initializeFresh(), isA<Ok>());
        expect(await opened.close(), isA<Ok>());
      } finally {
        await exclusive.close();
      }
      admission = await gate.acquire(
        exclusive: false,
        timeout: Duration.zero,
      ) as RuntimeAdmission;
      inventory = value(
        await SecretsInventory.open(
          authority: SessionAuthority(),
          file: file,
          admission: admission,
          backupVerification: _Verified(),
        ),
      );
      final parent = value(
        await Secrets(
          authority: unlockedSessionAuthority(),
          scratchDirectory: () async => directory.path,
        ).generate(),
      ).id;
      expect(
        await inventory.registerWallet(
          RegisteredWallet(
            id: 'wpkh([${parent.hex}/84h/1h/0h]):regtest',
            secretFingerprint: parent.hex,
            masterFingerprint: parent.hex,
            signer: 'local',
            network: 'bitcoinRegtest',
            xpub: 'public-marker',
            externalDescriptor: 'wpkh(public-marker/0/*)',
            internalDescriptor: 'wpkh(public-marker/1/*)',
            label: null,
            birthday: null,
            isDefault: true,
          ),
        ),
        isA<Ok>(),
      );
      expect(await inventory.setBackgroundEnabled(true), isA<Ok>());
      access = value(
        await ArkBackgroundAccess.open(file: file, admission: admission),
      );
      owner = ArkAccountId(
        parent: parent,
        network: BitcoinNetwork.regtest,
        serverIdentity: account().serverIdentity,
      );
    });

    tearDown(() async {
      await access.close();
      await inventory.close();
      await admission.close();
      await directory.delete(recursive: true);
    });

    test(
      'a PIN on another view cancels the alarm of the unprotected view and '
      're-arms nothing',
      skip: multiViewSupported
          ? false
          : 'run with --dart-define=BULL_MULTI_VIEW=true',
      () async {
        final path = '${directory.path}/reminders.sqlite';
        final gateway = Gateway();
        final foreground = value(
          SqliteArkReminderRepository.open(
            path: path,
            notifications: gateway,
            title: 'Urgent',
            body: 'Open Ark',
            foreground: true,
            initializeNew: true,
          ),
        );
        expect(
          await UpdateArkExpiryWarningUsecase(foreground)
              .execute(observed(owner: owner, vtxos: [vtxo('v', 800)])),
          isA<Ok>(),
        );
        final scheduled = gateway.actions.single;
        expect(scheduled, startsWith('schedule:'));
        final id = scheduled.substring('schedule:'.length);
        await foreground.close();
        gateway.actions.clear();

        // A second view, holding nothing of the first, gets its own PIN; the
        // view holding the Ark parent stays unprotected and authorized.
        expect(await inventory.lock(), isTrue);
        final views = value(await inventory.authenticate('')).views;
        if (views == null) fail('the unprotected view did not open');
        final created = value(await views.administration.create(name: 'B'));
        value(await views.activate(created.id));
        expect(await inventory.setCredential('1234'), isA<Ok>());
        expect(await inventory.lock(), isTrue);

        final reminders = value(
          openBackgroundReminders(
            path: path,
            notifications: gateway,
            title: 'Urgent',
            body: 'Open Ark',
            access: access,
          ),
        );
        addTearDown(reminders.close);

        expect(await reminders.reapplyStored(), isA<Ok>());
        expect(gateway.actions, ['cancel:$id']);
      },
    );

    test('the task wires the veto to the inventory, and closed without one in '
        'a build with multiple views', () async {
      expect(await backgroundExitVeto(null)(), multiViewSupported);
      expect(await backgroundExitVeto(access)(), isFalse);
      expect(await inventory.setCredential('1234'), isA<Ok>());
      expect(await backgroundExitVeto(access)(), multiViewSupported);
    });

    test('creating the PIN cancels the armed alarm at once in a build with '
        'multiple views, through the foreground host', () async {
      Directory('${directory.path}/ark').createSync();
      final path = '${directory.path}/ark/reminders.sqlite';
      final gateway = Gateway();
      final foreground = value(
        SqliteArkReminderRepository.open(
          path: path,
          notifications: gateway,
          title: 'Urgent',
          body: 'Open Ark',
          foreground: true,
          initializeNew: true,
        ),
      );
      expect(
        await UpdateArkExpiryWarningUsecase(foreground)
            .execute(observed(owner: owner, vtxos: [vtxo('v', 800)])),
        isA<Ok>(),
      );
      final id = gateway.actions.single.substring('schedule:'.length);
      await foreground.close();
      gateway.actions.clear();

      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => directory.path);
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final host = ArkForegroundHost(
        GetIt.asNewInstance(),
        arkUrl: Uri.parse('http://ark.regtest'),
        primaryEsploraUrl: Uri.parse('http://chain.regtest'),
        initializeNew: false,
        boardFunding: () => throw UnimplementedError(),
        inventory: inventory,
        backgroundVetoChanges: inventory.backgroundVetoChanges,
        reminderNotifications: gateway,
      );
      addTearDown(host.close);

      expect(await inventory.setCredential('1234'), isA<Ok>());
      await pumpEventQueue();
      await host.withdrawals;

      expect(
        gateway.actions,
        multiViewSupported ? ['cancel:$id'] : isEmpty,
        reason: multiViewSupported
            ? 'the alarm must not wait for the next background run'
            : 'a build without multiple views keeps today\'s schedule',
      );
    });
  });
}
