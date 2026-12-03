import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:preferences/preferences.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/sp_session_guard.dart';
import 'package:silent/src/domain/usecases/create_sp_wallet_usecase.dart';
import 'package:silent/src/domain/usecases/ensure_sp_session_usecase.dart';
import 'package:silent/src/domain/usecases/revoke_sp_wallet_usecase.dart';
import 'package:silent/src/domain/usecases/scan_sp_wallet_usecase.dart';

import '../../sp_fakes.dart';

class _Preferences extends Mock implements Preferences {}

/// The process dies right after the account directory, and the revoke
/// marker in it, are gone.
class _Killed extends Error {}

class _KilledAfterDirDelete extends FakeSpAccountRepository {
  bool armed = true;

  _KilledAfterDirDelete() : super(hasSessionValue: false);

  @override
  Future<Result<void, SilentFailure>> deleteAccountDir() async {
    await super.deleteAccountDir();
    if (armed) throw _Killed();
    return const Ok(null);
  }
}

/// The view's default seed is [defaultSeed], not the previous owner.
class _Secrets extends MockGetSpSecretUsecase {
  final Fingerprint defaultSeed;

  _Secrets(this.defaultSeed);

  @override
  Future<Result<Fingerprint, SilentFailure>> defaultOwner(
    BitcoinNetwork network,
  ) async => Ok(defaultSeed);
}

// A revoke of seed A interrupted after its marker, with a backup of A left,
// resumed by setup from a view that holds A but defaults to seed B.
void main() {
  const network = BitcoinNetwork.testnet;
  final seedA = Fingerprint('0badc0de');
  final seedB = Fingerprint('0decade0');
  late _KilledAfterDirDelete account;
  late FakeSpBackendConfigRepository configs;
  late CreateSpWalletUsecase create;

  setUpAll(() => registerFallbackValue(network));

  setUp(() async {
    account = _KilledAfterDirDelete()
      ..armed = false
      ..sentinel = true
      ..accountDir = true
      ..hasBackupDirs = true
      ..backupOwner = seedA;
    configs = FakeSpBackendConfigRepository();
    await configs.saveOwned(spBackendConfig(network: network), seedA);
    final preferences = _Preferences();
    when(preferences.fetch).thenAnswer(
      (_) async => const Ok(
        SettingsEntity(
          environment: Environment.testnet,
          bitcoinUnit: BitcoinUnit.sats,
          currencyCode: 'CAD',
          isSuperuser: true,
          isDevModeEnabled: true,
        ),
      ),
    );
    final secrets = _Secrets(seedB);
    final secret = await spSecret();
    when(() => secrets.execute(any())).thenAnswer((_) async => Ok(secret));
    create = CreateSpWalletUsecase(
      getSpSecretUsecase: secrets,
      settingsRepository: preferences,
      repository: account,
      files: account,
      configRepository: configs,
      instances: resolveSpInstances(
        configs,
        view: FakeSilentViewScope(seeds: {seedA, seedB}, legacy: false),
      ),
      scanSpWalletUsecase: ScanSpWalletUsecase(
        getSpFeatureGateUsecase: FakeSpFeatureGateUsecase(),
        repository: account,
      ),
      guard: SpSessionGuard(),
    );
  });

  Future<Result<void, SilentFailure>> run() => create.execute(
    network: network,
    blindbitUrl: 'https://blindbit.example',
    electrumUrl: 'ssl://electrum.example:50002',
    scanFromNow: false,
  );

  test(
    'setup completes A\'s revoke, backups included, before B owns it',
    () async {
      final result = await run();

      expect(result, isA<Ok<void, SilentFailure>>());
      expect(account.hasBackupDirs, isFalse, reason: 'no backup of A survives');
      expect(account.orphanBackupDeletes, 1);
      expect(configs.owner, seedB);
      expect(account.createCount, 1);
    },
  );

  test('a backup of A that cannot be removed refuses the new owner', () async {
    account.backupDeleteShouldFail = true;

    final result = await run();

    expect((result as Err).failure, isA<SilentSetupCleanupFailed>());
    expect(account.hasBackupDirs, isTrue);
    expect(configs.owner, seedA);
    expect(account.createCount, 0);
  });

  /// A restart: a fresh open of whatever the crash left behind.
  Future<Result<Object?, SilentFailure>> restartAndOpen() async {
    account.hasSessionValue = false;
    final secrets = MockGetSpSecretUsecase();
    final secret = await spSecret();
    when(() => secrets.execute(any())).thenAnswer((_) async => Ok(secret));
    return EnsureSpSessionUsecase(
      getSpFeatureGateUsecase: FakeSpFeatureGateUsecase(),
      repository: account,
      files: account,
      instances: resolveSpInstances(
        configs,
        view: FakeSilentViewScope(seeds: {seedA, seedB}, legacy: false),
      ),
      getSpSecretUsecase: secrets,
    ).execute();
  }

  test(
    'a crash after setup removed A\'s marked directory never reopens A',
    () async {
      account.armed = true;

      await expectLater(run(), throwsA(isA<_Killed>()));
      expect(account.sentinel, isFalse, reason: 'the marker went with the dir');
      expect(configs.owner, seedA);
      final reopened = await restartAndOpen();

      expect((reopened as Ok).value, isNull);
      expect(account.createCount, 0);
      expect(account.hasSession, isFalse);
    },
  );

  test('a crash after revoke removed the directory never reopens it', () async {
    account
      ..sentinel = false
      ..hasSessionValue = true
      ..armed = true;
    final revoke = RevokeSpWalletUsecase(
      repository: account,
      files: account,
      configRepository: configs,
      instances: resolveSpInstances(
        configs,
        view: FakeSilentViewScope(seeds: {seedA}, legacy: false),
      ),
      guard: SpSessionGuard(),
    );

    // The revoke reports the interruption; the config delete never ran.
    expect(await revoke.execute(), isA<Err<void, SilentFailure>>());
    expect(account.accountDir, isFalse);
    expect(configs.owner, seedA);
    final reopened = await restartAndOpen();

    expect((reopened as Ok).value, isNull);
    expect(account.createCount, 0);
  });

  test('setup after that crash completes the revoke and B owns it', () async {
    account.armed = true;
    await expectLater(run(), throwsA(isA<_Killed>()));
    account.armed = false;

    final result = await run();

    expect(result, isA<Ok<void, SilentFailure>>());
    expect(configs.owner, seedB);
    expect(configs.revoked, isFalse);
  });

  test('an ownerless leftover inside A\'s revoke is A\'s residue', () async {
    account.backupOwner = null;

    final result = await run();

    expect(result, isA<Ok<void, SilentFailure>>());
    expect(account.hasBackupDirs, isFalse);
    expect(configs.owner, seedB);
  });
}
