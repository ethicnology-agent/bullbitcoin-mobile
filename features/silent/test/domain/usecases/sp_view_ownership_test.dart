import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:preferences/preferences.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/sp_session_guard.dart';
import 'package:silent/src/domain/usecases/check_sp_wallet_setup_usecase.dart';
import 'package:silent/src/domain/usecases/ensure_sp_session_usecase.dart';
import 'package:silent/src/domain/usecases/get_sp_feature_gate_usecase.dart';
import 'package:silent/src/domain/usecases/is_sp_scanning_usecase.dart';
import 'package:silent/src/domain/usecases/load_sp_backend_config_usecase.dart';
import 'package:silent/src/domain/usecases/update_sp_backend_config_usecase.dart';

import '../../sp_fakes.dart';

class _Preferences extends Mock implements Preferences {}

class _Session extends Mock implements EnsureSpSessionUsecase {}

// A view that does not hold the owner seed must read exactly like an
// installation where Silent Payments was never set up.
void main() {
  final owner = Fingerprint('0badc0de');
  late FakeSpBackendConfigRepository configs;
  late FakeSpAccountRepository account;
  late FakeSilentViewScope view;
  late _Preferences preferences;

  setUp(() async {
    configs = FakeSpBackendConfigRepository();
    account = FakeSpAccountRepository(
      hasSessionValue: false,
      networkValue: BitcoinNetwork.mainnet,
    );
    view = FakeSilentViewScope(seeds: {testSpOwner}, legacy: false);
    preferences = _Preferences();
    when(preferences.fetch).thenAnswer(
      (_) async => const Ok(
        SettingsEntity(
          environment: Environment.mainnet,
          bitcoinUnit: BitcoinUnit.sats,
          currencyCode: 'CAD',
          isSuperuser: true,
          isDevModeEnabled: true,
        ),
      ),
    );
    await configs.saveOwned(
      spBackendConfig(network: BitcoinNetwork.mainnet),
      owner,
    );
  });

  GetSpFeatureGateUsecase gate() => GetSpFeatureGateUsecase(
    settingsRepository: preferences,
    instances: resolveSpInstances(configs, view: view),
  );

  CheckSpWalletSetupUsecase setup() => CheckSpWalletSetupUsecase(
    configRepository: configs,
    instances: resolveSpInstances(configs, view: view),
    files: account,
  );

  group('a view without the owner seed', () {
    test('sees the feature enabled but nothing set up', () async {
      expect(await gate().execute(allowUnconfigured: true), isTrue);
      expect(await gate().execute(), isFalse);
      final checked = await setup().execute();
      expect((checked as Ok<bool, SilentFailure>).value, isFalse);
      expect(configs.isSetUpNow, isFalse);
    });

    test('loads no backend settings', () async {
      final loaded = await LoadSpBackendConfigUsecase(
        instances: resolveSpInstances(configs, view: view),
      ).execute();

      expect((loaded as Ok).value, isNull);
    });

    test('cannot change the backend of the hidden instance', () async {
      final session = _Session();
      final result =
          await UpdateSpBackendConfigUsecase(
            gate: gate(),
            account: account,
            files: account,
            configs: configs,
            instances: resolveSpInstances(configs, view: view),
            ensureSession: session,
            isScanning: IsSpScanningUsecase(repository: account),
            guard: SpSessionGuard(),
          ).execute(
            network: BitcoinNetwork.mainnet,
            blindbitUrl: 'https://blindbit.other',
          );

      expect((result as Err).failure, isA<SilentNotSetUp>());
      expect(
        (await configs.fetch() as Ok).value,
        spBackendConfig(network: BitcoinNetwork.mainnet),
      );
      expect(configs.owner, owner);
      verifyZeroInteractions(session);
    });
  });

  test('the owner view sees the instance set up', () async {
    view.seeds = {owner};

    expect(await gate().execute(), isTrue);
    final checked = await setup().execute();
    expect((checked as Ok<bool, SilentFailure>).value, isTrue);
  });

  test('a shared owner seed is seen by every view holding it', () async {
    final first = FakeSilentViewScope(seeds: {owner}, legacy: false);
    final second = FakeSilentViewScope(seeds: {owner, testSpOwner});

    for (final scope in [first, second]) {
      view = scope;
      final checked = await setup().execute();
      expect((checked as Ok<bool, SilentFailure>).value, isTrue);
    }
  });
}
