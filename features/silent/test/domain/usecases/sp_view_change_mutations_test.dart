import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:preferences/preferences.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/repositories/sp_backend_config_repository.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/sp_session_guard.dart';
import 'package:silent/src/domain/usecases/create_sp_wallet_usecase.dart';
import 'package:silent/src/domain/usecases/ensure_sp_session_usecase.dart';
import 'package:silent/src/domain/usecases/is_sp_scanning_usecase.dart';
import 'package:silent/src/domain/usecases/recreate_sp_wallet_usecase.dart';
import 'package:silent/src/domain/usecases/revoke_sp_wallet_usecase.dart';
import 'package:silent/src/domain/usecases/scan_sp_wallet_usecase.dart';
import 'package:silent/src/domain/usecases/update_sp_backend_config_usecase.dart';

import '../../sp_fakes.dart';

class _Preferences extends Mock implements Preferences {}

class _Session extends Mock implements EnsureSpSessionUsecase {}

/// Switches the active view while the instance is being read.
class _SwitchOnRead extends FakeSpBackendConfigRepository {
  bool armed = false;

  @override
  Future<Result<SpStoredBackend?, SilentFailure>> fetchStored() async {
    if (armed) {
      armed = false;
      invalidateSetUpNow();
    }
    return super.fetchStored();
  }
}

// Every account mutation acts only for the view that asked: a view change
// while it waits for the guard, or while it resolves the instance, refuses it
// with the config, the account directory and its backups untouched.
void main() {
  const network = BitcoinNetwork.testnet;
  late FakeSpAccountRepository account;
  late _SwitchOnRead configs;
  late FakeSilentViewScope view;
  late SpSessionGuard guard;

  setUpAll(() => registerFallbackValue(network));

  setUp(() async {
    account = FakeSpAccountRepository(networkValue: network)
      ..accountDir = true
      ..hasBackupDirs = true;
    configs = _SwitchOnRead();
    await configs.saveOwned(spBackendConfig(network: network), testSpOwner);
    // The asking view does not hold the owner seed; the owner view takes over
    // while the mutation waits.
    view = FakeSilentViewScope(seeds: {}, legacy: false);
    guard = SpSessionGuard();
  });

  void expectIntact() {
    expect(account.accountDir, isTrue);
    expect(account.hasBackupDirs, isTrue);
    expect(account.sentinel, isFalse);
    expect(account.orphanBackupDeletes, 0);
    expect(account.createCount, 0);
    expect(account.hasSession, isTrue);
    expect(configs.deleteCount, 0);
    expect(configs.owner, testSpOwner);
  }

  /// Runs [mutation] while the guard is held, and hands the guard back only
  /// after the owner view became active.
  Future<Result<T, SilentFailure>> whileOwnerTakesOver<T>(
    Future<Result<T, SilentFailure>> Function() mutation,
  ) async {
    final held = Completer<void>();
    final holding = guard.exclusive(() => held.future);
    final pending = mutation();
    view.seeds = {testSpOwner};
    configs.invalidateSetUpNow();
    held.complete();
    await holding;
    return pending;
  }

  RevokeSpWalletUsecase revoke() => RevokeSpWalletUsecase(
    repository: account,
    files: account,
    configRepository: configs,
    instances: resolveSpInstances(configs, view: view),
    guard: guard,
  );

  test(
    'revoke: a switch while resolving the instance touches nothing',
    () async {
      view.seeds = {testSpOwner};
      configs.armed = true;

      final result = await revoke().execute();

      expect((result as Err).failure, isA<SilentUnexpected>());
      expectIntact();
    },
  );

  test('create: a view switch during the wait creates nothing', () async {
    // Nothing is set up yet, so without the check the setup would proceed.
    await configs.delete();
    configs.deleteCount = 0;
    account
      ..accountDir = false
      ..hasBackupDirs = false
      ..hasSessionValue = false;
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
    final secrets = MockGetSpSecretUsecase();
    final secret = await spSecret();
    when(() => secrets.execute(any())).thenAnswer((_) async => Ok(secret));
    final create = CreateSpWalletUsecase(
      getSpSecretUsecase: secrets,
      settingsRepository: preferences,
      repository: account,
      files: account,
      configRepository: configs,
      instances: resolveSpInstances(configs, view: view),
      scanSpWalletUsecase: ScanSpWalletUsecase(
        getSpFeatureGateUsecase: FakeSpFeatureGateUsecase(),
        repository: account,
      ),
      guard: guard,
    );

    final result = await whileOwnerTakesOver(
      () => create.execute(
        network: network,
        blindbitUrl: 'https://blindbit.example',
        electrumUrl: 'ssl://electrum.example:50002',
        scanFromNow: false,
      ),
    );

    expect((result as Err).failure, isA<SilentUnexpected>());
    expect(account.createCount, 0);
    expect(account.accountDir, isFalse);
    expect(configs.owner, isNull);
    expect((await configs.fetch() as Ok).value, isNull);
  });

  test('recreate: the owner view taking over during the wait', () async {
    final secrets = MockGetSpSecretUsecase();
    final secret = await spSecret();
    when(() => secrets.execute(any())).thenAnswer((_) async => Ok(secret));
    final recreate = RecreateSpWalletUsecase(
      getSpFeatureGateUsecase: FakeSpFeatureGateUsecase(),
      getSpSecretUsecase: secrets,
      repository: account,
      files: account,
      configRepository: configs,
      instances: resolveSpInstances(configs, view: view),
      ensureSpSessionUsecase: _Session(),
      guard: guard,
    );

    final result = await whileOwnerTakesOver(
      () => recreate.execute(
        network: network,
        blindbitUrl: 'https://blindbit.example',
        electrumUrl: 'ssl://electrum.example:50002',
      ),
    );

    expect((result as Err).failure, isA<SilentUnexpected>());
    expectIntact();
  });

  test('update: the owner view taking over during the wait', () async {
    final session = _Session();
    final update = UpdateSpBackendConfigUsecase(
      gate: FakeSpFeatureGateUsecase(),
      account: account,
      files: account,
      configs: configs,
      instances: resolveSpInstances(configs, view: view),
      ensureSession: session,
      isScanning: IsSpScanningUsecase(repository: account),
      guard: guard,
    );

    final result = await whileOwnerTakesOver(
      () => update.execute(
        network: network,
        blindbitUrl: 'https://blindbit.other',
      ),
    );

    expect((result as Err).failure, isA<SilentUnexpected>());
    expectIntact();
    expect(
      (await configs.fetch() as Ok).value,
      spBackendConfig(network: network),
    );
    verifyZeroInteractions(session);
  });

  test('revoke: the owner view taking over during the wait', () async {
    final result = await whileOwnerTakesOver(() => revoke().execute());

    expect((result as Err).failure, isA<SilentUnexpected>());
    expectIntact();
  });
}
