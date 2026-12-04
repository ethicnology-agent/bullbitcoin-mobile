import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:preferences/preferences.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart' show Secret;
import 'package:silent/src/domain/entities/sp_backend_config.dart';
import 'package:silent/src/domain/entities/sp_instance.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/sp_config.dart';
import 'package:silent/src/domain/sp_session_guard.dart';
import 'package:silent/src/domain/usecases/create_sp_wallet_usecase.dart';
import 'package:silent/src/domain/usecases/ensure_sp_session_usecase.dart';
import 'package:silent/src/domain/usecases/is_sp_scanning_usecase.dart';
import 'package:silent/src/domain/usecases/scan_sp_wallet_usecase.dart';
import 'package:silent/src/domain/usecases/update_sp_backend_config_usecase.dart';

import '../../sp_fakes.dart';

class _Preferences extends Mock implements Preferences {}

class _Session extends Mock implements EnsureSpSessionUsecase {}

/// A native create that writes the account dir and then fails, optionally
/// after the view changed.
class _PartialCreate extends FakeSpAccountRepository {
  void Function()? during;

  _PartialCreate()
    : super(hasSessionValue: false, networkValue: BitcoinNetwork.testnet);

  @override
  Future<Result<void, SilentFailure>> createFromSecret({
    required BitcoinNetwork network,
    required Secret secret,
    required String blindbitUrl,
    required String electrumUrl,
    int fetchConcurrencyFactor = SpConfig.defaultFetchConcurrencyFactor,
    int matchConcurrencyFactor = SpConfig.defaultMatchConcurrencyFactor,
    int minScanAmountSat = SpConfig.defaultMinScanAmountSat,
  }) async {
    accountDir = true;
    during?.call();
    return const Err(SilentUnexpected('native create failed'));
  }
}

/// Switches the view when a save lands.
class _SwitchOnSave extends FakeSpBackendConfigRepository {
  bool armed = false;

  @override
  Future<Result<void, SilentFailure>> save(SpBackendConfig config) async {
    final saved = await super.save(config);
    if (armed) {
      armed = false;
      invalidateSetUpNow();
    }
    return saved;
  }
}

/// A sole legacy view whose sole-view read fails from the second call on.
class _FailsSecondRead extends FakeSilentViewScope {
  int reads = 0;

  @override
  Future<Result<bool, SilentFailure>> isSoleView() async {
    if (++reads > 1) return const Err(SilentUnexpected('view read failed'));
    return const Ok(true);
  }
}

void main() {
  setUpAll(() => registerFallbackValue(testSpOwner));

  setUpAll(() => registerFallbackValue(BitcoinNetwork.testnet));

  group('a failed native create', () {
    late _PartialCreate account;
    late FakeSpBackendConfigRepository configs;
    late CreateSpWalletUsecase create;

    setUp(() async {
      account = _PartialCreate()..accountDir = false;
      configs = FakeSpBackendConfigRepository();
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
      create = CreateSpWalletUsecase(
        getSpSecretUsecase: secrets,
        settingsRepository: preferences,
        repository: account,
        files: account,
        configRepository: configs,
        instances: resolveSpInstances(configs),
        scanSpWalletUsecase: ScanSpWalletUsecase(
          getSpFeatureGateUsecase: FakeSpFeatureGateUsecase(),
          repository: account,
        ),
        guard: SpSessionGuard(),
      );
    });

    Future<Result<void, SilentFailure>> run() => create.execute(
      network: BitcoinNetwork.testnet,
      blindbitUrl: 'https://blindbit.example',
      electrumUrl: 'ssl://electrum.example:50002',
      scanFromNow: false,
    );

    test(
      'removes its own files with its config, so setup can run again',
      () async {
        expect(await run(), isA<Err<void, SilentFailure>>());

        expect(account.accountDir, isFalse);
        expect((await configs.fetch() as Ok).value, isNull);
        expect(configs.owner, isNull);
      },
    );

    test('after a view change it keeps files and config together', () async {
      account.during = configs.invalidateSetUpNow;

      expect(await run(), isA<Err<void, SilentFailure>>());

      expect(account.accountDir, isTrue);
      expect((await configs.fetch() as Ok).value, isNotNull);
      expect(configs.owner, testSpOwner);
    });
  });

  group('a backend update with the view changing at each step', () {
    const network = BitcoinNetwork.mainnet;
    final previous = spBackendConfig(
      network: network,
      blindbitUrl: 'https://blindbit.old',
    );
    late MockSpAccountRepository account;
    late _SwitchOnSave configs;
    late _Session session;
    late FakeSpFeatureGateUsecase gate;

    setUp(() async {
      account = MockSpAccountRepository();
      configs = _SwitchOnSave();
      await configs.saveOwned(previous, testSpOwner);
      session = _Session();
      gate = FakeSpFeatureGateUsecase();
      when(() => account.adoptNewestBackup(owner: any(named: 'owner')))
          .thenAnswer((_) async => const Ok(false));
      when(account.hasRevokedSentinel).thenAnswer((_) async => const Ok(false));
      when(account.accountDirExists).thenAnswer((_) async => const Ok(true));
      when(() => account.isScanningCached).thenReturn(false);
      when(account.dispose).thenAnswer((_) async => const Ok(null));
      when(() => session.execute(allowDuringTeardown: true))
          .thenAnswer((_) async => Ok(spWallet()));
    });

    Future<Result<bool, SilentFailure>> change() =>
        UpdateSpBackendConfigUsecase(
          gate: gate,
          account: account,
          files: account,
          configs: configs,
          instances: resolveSpInstances(configs),
          ensureSession: session,
          isScanning: IsSpScanningUsecase(repository: account),
          guard: SpSessionGuard(),
        ).execute(network: network, blindbitUrl: 'https://blindbit.new');

    void switchOn(String step) {
      void flip() => configs.invalidateSetUpNow();
      switch (step) {
        case 'first gate read':
          var reads = 0;
          gate.onCheck = () {
            if (++reads == 1) flip();
          };
        case 'backup recovery':
          when(() => account.adoptNewestBackup(owner: any(named: 'owner')))
              .thenAnswer((_) async {
                flip();
                return const Ok(false);
              });
        case 'sentinel read':
          when(account.hasRevokedSentinel).thenAnswer((_) async {
            flip();
            return const Ok(false);
          });
        case 'dir read':
          when(account.accountDirExists).thenAnswer((_) async {
            flip();
            return const Ok(true);
          });
        case 'second gate read':
          var reads = 0;
          gate.onCheck = () {
            if (++reads == 2) flip();
          };
        case 'close':
          var closes = 0;
          when(account.dispose).thenAnswer((_) async {
            if (++closes == 1) flip();
            return const Ok(null);
          });
        case 'save':
          configs.armed = true;
        case 'reopen':
          when(() => session.execute(allowDuringTeardown: true))
              .thenAnswer((_) async {
                flip();
                return Ok(spWallet());
              });
      }
    }

    for (final step in [
      'first gate read',
      'backup recovery',
      'sentinel read',
      'dir read',
      'second gate read',
      'close',
      'save',
      'reopen',
    ]) {
      test(
        '$step: refused, previous config kept, nothing reopened for the next view',
        () async {
          switchOn(step);

          final result = await change();

          expect((result as Err).failure, isA<SilentUnexpected>());
          expect((await configs.fetch() as Ok).value, previous);
          expect(configs.owner, testSpOwner);
          if (step == 'reopen') {
            verify(() => session.execute(allowDuringTeardown: true)).called(1);
          } else {
            verifyNever(() => session.execute(allowDuringTeardown: true));
          }
          if (step == 'first gate read') {
            verifyNever(
              () => account.adoptNewestBackup(owner: any(named: 'owner')),
            );
          }
          if (step == 'reopen') verify(account.dispose).called(2);
        },
      );
    }
  });

  test('a scope failure inside the adoption claim is a failure', () async {
    final configs = FakeSpBackendConfigRepository();
    await configs.save(spBackendConfig());
    final instances = resolveSpInstances(configs, view: _FailsSecondRead());

    final result = await instances.execute();

    expect((result as Err).failure, isA<SilentUnexpected>());
    expect(configs.owner, isNull);
    expect(result, isNot(isA<Ok<SpInstance, SilentFailure>>()));
  });
}
