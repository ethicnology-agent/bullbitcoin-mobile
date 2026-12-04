import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/custody.dart';
import 'package:silent/src/domain/ports/sp_account_files_port.dart';
import 'package:silent/src/domain/repositories/sp_backend_config_repository.dart';
import 'package:silent/setup.dart';

import '../sp_fakes.dart';

void main() {
  final owner = Fingerprint('aabbccdd');
  final other = Fingerprint('01020304');
  late GetIt services;
  late FakeSpBackendConfigRepository config;
  late FakeSpAccountRepository files;
  late SilentFeature feature;

  setUp(() {
    services = GetIt.asNewInstance();
    addTearDown(services.reset);
    config = FakeSpBackendConfigRepository();
    files = FakeSpAccountRepository(accountDir: false);
    services.registerSingleton<SpBackendConfigRepository>(config);
    services.registerSingleton<SpAccountFilesPort>(files);
    feature = SilentFeature.forTesting(services);
  });

  test('the instance owner stays held until the instance is removed', () async {
    expect(await config.saveOwned(spBackendConfig(), owner), isA<Ok>());
    expect(await feature.seedDeletionHold(owner), CustodyHold.held);
    expect(await feature.seedDeletionHold(other), CustodyHold.none);
    expect(await config.delete(), isA<Ok>());
    expect(await feature.seedDeletionHold(owner), CustodyHold.none);
  });

  test('an orphan account or backup keeps custody after config loss', () async {
    files.accountDir = true;
    expect(await feature.seedDeletionHold(owner), CustodyHold.unknown);
    files.accountDir = false;
    files.hasBackupDirs = true;
    files.backupOwner = owner;
    expect(await feature.seedDeletionHold(owner), CustodyHold.held);
    expect(await feature.seedDeletionHold(other), CustodyHold.unknown);
    files.hasBackupDirs = false;
    expect(await feature.seedDeletionHold(owner), CustodyHold.none);
  });

  test('an unreadable or legacy config cannot clear a dependency', () async {
    expect(await config.save(spBackendConfig()), isA<Ok>());
    expect(await feature.seedDeletionHold(owner), CustodyHold.unknown);
    config.readShouldFail = true;
    expect(await feature.seedDeletionHold(owner), CustodyHold.unknown);
  });
}
