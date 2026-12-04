import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/entities/sp_tx_draft.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/usecases/ensure_sp_session_usecase.dart';
import 'package:silent/src/domain/usecases/send_sp_payment_usecase.dart';

import '../../sp_fakes.dart';

/// Records the backup recovery instead of running it.
class _Files extends FakeSpAccountRepository {
  int adoptions = 0;

  _Files()
    : super(hasSessionValue: false, networkValue: BitcoinNetwork.testnet);

  @override
  Future<Result<bool, SilentFailure>> adoptNewestBackup({
    required Fingerprint owner,
  }) async {
    adoptions++;
    return const Ok(true);
  }
}

void main() {
  setUpAll(() {
    registerFallbackValue(BitcoinNetwork.testnet);
    registerFallbackValue(
      SilentTxDraft(
        id: '0',
        inputs: const [],
        outputs: const [],
        feeSat: Sats.zero,
        changeSat: Sats.zero,
      ),
    );
  });

  test(
    'a view change before the backup recovery leaves every backup in place',
    () async {
      final configs = FakeSpBackendConfigRepository();
      await configs.saveOwned(
        spBackendConfig(network: BitcoinNetwork.testnet),
        testSpOwner,
      );
      final files = _Files()
        ..accountDir = false
        ..hasBackupDirs = true;
      var gateReads = 0;
      final gate = FakeSpFeatureGateUsecase()
        ..onCheck = () {
          // The second gate read follows the ownership check: switch there.
          if (++gateReads == 2) configs.invalidateSetUpNow();
        };
      final secrets = MockGetSpSecretUsecase();
      final ensure = EnsureSpSessionUsecase(
        getSpFeatureGateUsecase: gate,
        repository: files,
        files: files,
        instances: resolveSpInstances(configs),
        getSpSecretUsecase: secrets,
      );

      final result = await ensure.execute();

      expect((result as Err).failure, isA<SilentUnexpected>());
      expect(files.adoptions, 0);
      expect(files.hasBackupDirs, isTrue);
      expect(files.createCount, 0);
      verifyNever(() => secrets.execute(any()));
    },
  );

  test('a view change during the seed read opens no account', () async {
    final configs = FakeSpBackendConfigRepository();
    await configs.saveOwned(
      spBackendConfig(network: BitcoinNetwork.testnet),
      testSpOwner,
    );
    final files = _Files()
      ..accountDir = true
      ..hasBackupDirs = false;
    final secrets = MockGetSpSecretUsecase();
    final secret = await spSecret();
    when(() => secrets.execute(any())).thenAnswer((_) async {
      configs.invalidateSetUpNow();
      return Ok(secret);
    });
    final ensure = EnsureSpSessionUsecase(
      getSpFeatureGateUsecase: FakeSpFeatureGateUsecase(),
      repository: files,
      files: files,
      instances: resolveSpInstances(configs),
      getSpSecretUsecase: secrets,
    );

    final result = await ensure.execute();

    expect((result as Err).failure, isA<SilentUnexpected>());
    expect(files.createCount, 0);
    expect(files.hasSession, isFalse);
    verify(() => secrets.execute(any())).called(1);
  });

  test('a view change before sending signs nothing', () async {
    final payments = MockSpAccountRepository();
    final gate = FakeSpFeatureGateUsecase();
    gate.onCheck = () => gate.viewGeneration++;
    final send = SendSpPaymentUsecase(
      getSpFeatureGateUsecase: gate,
      repository: payments,
    );

    final result = await send.execute(
      draft: SilentTxDraft(
        id: '0',
        inputs: const [],
        outputs: const [],
        feeSat: Sats.zero,
        changeSat: Sats.zero,
      ),
    );

    expect((result as Err).failure, isA<SilentUnexpected>());
    verifyNever(
      () => payments.finalizeSignBroadcast(
        draft: any(named: 'draft'),
        mayBroadcast: any(named: 'mayBroadcast'),
      ),
    );
  });
}
