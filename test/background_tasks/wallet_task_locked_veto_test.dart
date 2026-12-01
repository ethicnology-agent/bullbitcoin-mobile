import 'dart:io';

import 'package:background_tasks/background_tasks.dart';
import 'package:background_tasks/wallet_jobs.dart';
import 'package:bull_logger/bull_logger.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legacy_storage/app_database.dart' show SqliteDatabase;
import 'package:legacy_storage/coordination.dart';
import 'package:legacy_storage/legacy_storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/migration.dart' show SecretsImport;
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';

/// M5 on the wallet task: with multiple views supported and a credential, the
/// locked task stops before reading a descriptor or opening a notification
/// producer. The ordinary run proves a build without multiple views goes on as
/// before; `--dart-define=BULL_MULTI_VIEW=true` proves the veto.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late Directory locks;
  late PathProviderPlatform previousPaths;
  late RuntimeAdmission admission;
  late BackgroundTaskResources resources;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('wallet-task-veto-');
    locks = await Directory.systemTemp.createTemp('wallet-task-veto-lock-');
    log = Logger.replace(directory: locks);
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    FakeSecureStoragePlatform().install();
    final legacy = SqliteDatabase(
      NativeDatabase(File('${directory.path}/${SqliteDatabase.name}.sqlite')),
    );
    try {
      await legacy.select(legacy.settings).get();
    } finally {
      await legacy.close();
    }
    expect(await SqliteDatabase.isAtCurrentSchema(), isTrue);
    final gate = NativeFileGate(File('${locks.path}/lifecycle.lock'));
    final exclusive = await gate.acquire(
      exclusive: true,
      timeout: Duration.zero,
    ) as ExclusiveAdmission;
    try {
      final prepared = await SecretsImport(
        file: File('${directory.path}/databases/secrets.sqlite'),
      ).prepare(exclusive, OwnerOrigin.fresh);
      final owner = (prepared as Ok<PreparedOwner, LegacyImportFailure>).value;
      expect(await owner.initializeFresh(), isA<Ok>());
      expect(await owner.close(), isA<Ok>());
    } finally {
      await exclusive.close();
    }
    admission = await gate.acquire(
      exclusive: false,
      timeout: Duration.zero,
    ) as RuntimeAdmission;
    resources = BackgroundTaskResources(admission: admission);
  });

  tearDown(() async {
    await resources.close();
    await admission.close();
    PathProviderPlatform.instance = previousPaths;
    await log.flush();
    await locks.delete(recursive: true);
    await directory.delete(recursive: true);
  });

  Future<void> inventory({required bool protect}) async {
    final opened = await SecretsInventory.open(
      file: File('${directory.path}/databases/secrets.sqlite'),
      admission: admission,
      authority: SessionAuthority(),
    );
    final inventory = (opened as Ok<SecretsInventory, Failure>).value;
    try {
      expect(
        await inventory.registerWallet(
          const RegisteredWallet(
            id: 'watch[01234567/84h/1h/0h]',
            secretFingerprint: null,
            masterFingerprint: '',
            signer: 'none',
            network: 'bitcoinTestnet',
            xpub: 'public-key-marker',
            externalDescriptor: 'wpkh(public-key-marker/0/*)',
            internalDescriptor: 'wpkh(public-key-marker/1/*)',
            label: null,
            birthday: null,
            isDefault: true,
          ),
        ),
        isA<Ok>(),
      );
      expect(await inventory.setBackgroundEnabled(true), isA<Ok>());
      if (protect) {
        expect(await inventory.setCredential('1234'), isA<Ok>());
        expect(await inventory.lock(), isTrue);
      }
    } finally {
      await inventory.close();
    }
  }

  /// Runs the task's setup. Without a preferences file, a task that goes past
  /// the veto asks to be retried, as it always has.
  Future<({BackgroundTaskExecutionResult result, bool notifications})>
  run() async {
    var notifications = false;
    final handler = await setupBackgroundWalletTask(
      resources,
      directory,
      Stopwatch()..start(),
      preferencesFile: File('${directory.path}/databases/preferences.sqlite'),
      intervals: const SharedPreferencesBackgroundSyncIntervalRepository(),
      openNotifications: (_, _, _) async {
        notifications = true;
        return null;
      },
      paymentCopy: (_) =>
          (_) => (title: 'title', body: 'body'),
    );
    return (result: await handler(), notifications: notifications);
  }

  test('without a credential the task goes on as before', () async {
    await inventory(protect: false);
    final ran = await run();
    expect(ran.result.status, BackgroundTaskExecutionStatus.retry);
    expect(ran.notifications, isFalse);
  });

  test('a PIN stops the locked task only in a build with multiple views, '
      'before any descriptor or notification producer', () async {
    await inventory(protect: true);
    final ran = await run();
    expect(
      ran.result.status,
      multiViewSupported
          ? BackgroundTaskExecutionStatus.success
          : BackgroundTaskExecutionStatus.retry,
      reason: multiViewSupported
          ? 'the veto settles the run without retrying it'
          : 'a build without multiple views keeps today\'s path',
    );
    expect(ran.notifications, isFalse);
  });
}

final class _Paths extends PathProviderPlatform {
  final String path;
  _Paths(this.path);

  @override
  Future<String> getApplicationDocumentsPath() async => path;

  @override
  Future<String> getApplicationSupportPath() async => path;

  @override
  Future<String> getTemporaryPath() async => path;
}
