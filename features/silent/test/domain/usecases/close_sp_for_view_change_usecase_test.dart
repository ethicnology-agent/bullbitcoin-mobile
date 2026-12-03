import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/entities/sp_update.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/sp_session_guard.dart';
import 'package:silent/src/domain/usecases/close_sp_for_view_change_usecase.dart';

import '../../sp_fakes.dart';

void main() {
  late FakeSpBackendConfigRepository configs;
  late FakeSpAccountRepository account;

  setUp(() async {
    configs = FakeSpBackendConfigRepository();
    account = FakeSpAccountRepository();
    await configs.saveOwned(spBackendConfig(), testSpOwner);
  });

  group('CloseSpForViewChangeUsecase', () {
    test('closes the live account and keeps everything on disk', () async {
      account
        ..hasSessionValue = true
        ..accountDir = true;
      configs.setIsSetUpNow(isSetUp: true);
      final updates = <SilentUpdate>[];
      final subscription = account.updates.listen(updates.add);
      addTearDown(subscription.cancel);

      final result = await CloseSpForViewChangeUsecase(
        repository: account,
        configRepository: configs,
        guard: SpSessionGuard(),
      ).execute();
      await pumpEventQueue();

      expect(result, isA<Ok<void, SilentFailure>>());
      expect(account.hasSession, isFalse);
      expect(configs.isSetUpNow, isFalse);
      expect(configs.setUpGeneration, 1);
      expect(updates, [isA<SilentSetupChanged>()]);
      expect(account.accountDir, isTrue);
      expect(account.sentinel, isFalse);
      expect(configs.owner, testSpOwner);
      expect(configs.deleteCount, 0);
    });
  });
}
