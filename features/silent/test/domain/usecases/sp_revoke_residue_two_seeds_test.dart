import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:preferences/preferences.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/sp_session_guard.dart';
import 'package:silent/src/domain/usecases/create_sp_wallet_usecase.dart';
import 'package:silent/src/domain/usecases/scan_sp_wallet_usecase.dart';

import '../../sp_fakes.dart';

class _Preferences extends Mock implements Preferences {}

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
  late FakeSpAccountRepository account;
  late FakeSpBackendConfigRepository configs;
  late CreateSpWalletUsecase create;

  setUpAll(() => registerFallbackValue(network));

  setUp(() async {
    account = FakeSpAccountRepository(hasSessionValue: false)
      ..sentinel = true
      ..accountDir = true
      ..hasBackupDirs = true;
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
}
