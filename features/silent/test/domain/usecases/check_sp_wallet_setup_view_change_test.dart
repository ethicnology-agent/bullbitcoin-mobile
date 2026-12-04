import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/usecases/check_sp_wallet_setup_usecase.dart';

import '../../sp_fakes.dart';

/// Holds the sentinel read open until the test releases it.
class _SlowSentinel extends FakeSpAccountRepository {
  final release = Completer<void>();
  final reading = Completer<void>();

  @override
  Future<Result<bool, SilentFailure>> hasRevokedSentinel() async {
    reading.complete();
    await release.future;
    return const Ok(false);
  }
}

void main() {
  test(
    'a view change during the sentinel read never admits the next view',
    () async {
      final configs = FakeSpBackendConfigRepository();
      await configs.saveOwned(spBackendConfig(), testSpOwner);
      final files = _SlowSentinel();
      final check = CheckSpWalletSetupUsecase(
        configRepository: configs,
        instances: resolveSpInstances(configs),
        files: files,
      );

      final pending = check.execute();
      await files.reading.future;
      // The owner view closes; the next view must not inherit its answer.
      configs.invalidateSetUpNow();
      files.release.complete();
      final result = await pending;

      expect((result as Ok<bool, SilentFailure>).value, isFalse);
      expect(configs.isSetUpNow, isFalse);
    },
  );

  test('an undisturbed read still publishes its answer', () async {
    final configs = FakeSpBackendConfigRepository();
    await configs.saveOwned(spBackendConfig(), testSpOwner);
    final files = _SlowSentinel();
    final check = CheckSpWalletSetupUsecase(
      configRepository: configs,
      instances: resolveSpInstances(configs),
      files: files,
    );

    final pending = check.execute();
    files.release.complete();

    expect((await pending as Ok<bool, SilentFailure>).value, isTrue);
    expect(configs.isSetUpNow, isTrue);
  });
}
