import 'dart:async';

import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/repositories/sp_backend_config_repository.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/usecases/revoke_sp_wallet_usecase.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../sp_fakes.dart';

import 'package:silent/src/domain/sp_session_guard.dart';

class MockSpBackendConfigRepository extends Mock
    implements SpBackendConfigRepository {}

// The revoke sequence lives here, not behind one repository call, because the
// order is what makes it safe: sentinel before dispose, backups before the
// account dir, and a sentinel put back when the delete only half succeeded.
// Each individual file operation is covered by SpAccountFilesRepository's test.
void main() {
  setUpAll(() => registerFallbackValue(testSpOwner));

  late MockSpAccountRepository accountRepo;
  late MockSpBackendConfigRepository configRepo;
  late RevokeSpWalletUsecase usecase;

  setUp(() {
    accountRepo = MockSpAccountRepository();
    configRepo = MockSpBackendConfigRepository();
    when(() => accountRepo.beginTeardown()).thenReturn(null);
    when(() => accountRepo.endTeardown()).thenReturn(null);
    when(() => accountRepo.notifySetupChanged()).thenReturn(null);
    when(() => accountRepo.hasSession).thenReturn(true);
    when(() => accountRepo.dispose()).thenAnswer((_) async => const Ok(null));
    when(() => accountRepo.accountDirExists())
        .thenAnswer((_) async => const Ok(true));
    when(
      () => accountRepo.writeRevokedSentinel(
        skipIfPresent: any(named: 'skipIfPresent'),
      ),
    ).thenAnswer((_) async => const Ok(null));
    when(() => accountRepo.deleteOrphanBackups(owner: any(named: 'owner')))
        .thenAnswer((_) async => const Ok(null));
    when(() => accountRepo.deleteAccountDir())
        .thenAnswer((_) async => const Ok(null));
    when(() => configRepo.setIsSetUpNow(isSetUp: false)).thenReturn(null);
    when(() => configRepo.delete()).thenAnswer((_) async => const Ok(null));
    when(configRepo.markRevoked).thenAnswer((_) async => const Ok(true));
    when(() => configRepo.setUpGeneration).thenReturn(0);
    when(configRepo.fetchStored).thenAnswer(
      (_) async =>
          Ok((config: spBackendConfig(), owner: testSpOwner, revoked: false)),
    );
    usecase = RevokeSpWalletUsecase(
      repository: accountRepo,
      files: accountRepo,
      configRepository: configRepo,
      instances: resolveSpInstances(configRepo),
      guard: SpSessionGuard(),
    );
  });

  group('RevokeSpWalletUsecase ordering', () {
    test('writes the sentinel BEFORE disposing the live session', () async {
      await usecase.execute();

      verifyInOrder([
        () => accountRepo.beginTeardown(),
        () => accountRepo.writeRevokedSentinel(),
        () => accountRepo.dispose(),
      ]);
    });

    test('sweeps the backups BEFORE deleting the account dir', () async {
      // The other order would strand a backup with no sentinel anywhere, which
      // the next session establish would adopt as a live wallet.
      await usecase.execute();

      verifyInOrder([
        () => accountRepo.deleteOrphanBackups(owner: any(named: 'owner')),
        () => accountRepo.deleteAccountDir(),
      ]);
    });

    test('revokes on disk, drops the config, then notifies, all bracketed by '
        'begin/endTeardown', () async {
      await usecase.execute();

      verifyInOrder([
        () => accountRepo.beginTeardown(),
        () => accountRepo.deleteAccountDir(),
        () => configRepo.delete(),
        () => accountRepo.notifySetupChanged(),
        () => accountRepo.endTeardown(),
      ]);
    });

    test(
      'no sentinel is written when there is no account dir to mark',
      () async {
        when(() => accountRepo.accountDirExists())
            .thenAnswer((_) async => const Ok(false));

        expect(await usecase.execute(), isA<Ok<void, SilentFailure>>());

        verifyNever(() => accountRepo.writeRevokedSentinel());
      },
    );

    test('a live session is not disposed when there is none', () async {
      when(() => accountRepo.hasSession).thenReturn(false);

      await usecase.execute();

      verifyNever(() => accountRepo.dispose());
    });
  });

  group('RevokeSpWalletUsecase failure paths', () {
    test('a dispose timeout does NOT abort the revoke', () async {
      // Aborting would leave a wallet that can never be deleted.
      when(
        () => accountRepo.dispose(),
      ).thenAnswer((_) async => const Err(SilentSessionBusy('still locked')));

      expect(await usecase.execute(), isA<Ok<void, SilentFailure>>());

      verify(() => accountRepo.deleteAccountDir()).called(1);
      verify(() => accountRepo.notifySetupChanged()).called(1);
    });

    test('a sentinel write failure stops before anything is deleted', () async {
      when(() => accountRepo.writeRevokedSentinel())
          .thenAnswer((_) async => const Err(SilentUnexpected('read-only fs')));

      expect(await usecase.execute(), isA<Err<void, SilentFailure>>());

      verifyNever(() => accountRepo.deleteAccountDir());
      verifyNever(() => configRepo.delete());
      verify(() => accountRepo.endTeardown()).called(1);
    });

    test('on a delete failure the sentinel is put back, SilentSetupChanged is '
        'emitted, and the failure is returned', () async {
      when(() => accountRepo.deleteAccountDir())
          .thenAnswer((_) async => const Err(SilentUnexpected('locked child')));

      final result = await usecase.execute();

      expect(
        result,
        isA<Err<void, SilentFailure>>(),
        reason: 'a delete failure must be reported, not swallowed',
      );
      // The delete may have removed the sentinel before failing on a locked
      // child, so it goes back on disk and the SP card is dropped.
      verify(() => accountRepo.writeRevokedSentinel(skipIfPresent: true))
          .called(1);
      verify(() => accountRepo.notifySetupChanged()).called(1);
      verifyNever(() => configRepo.delete());
      verify(() => accountRepo.endTeardown()).called(1);
    });

    test(
      'a config delete failure does not abort the revoke; it still notifies',
      () async {
        when(
          () => configRepo.delete(),
        ).thenAnswer((_) async => const Err(SilentUnexpected('config gone')));

        await usecase.execute();

        verify(() => accountRepo.notifySetupChanged()).called(1);
        verify(() => accountRepo.endTeardown()).called(1);
      },
    );

    test(
      'a throw anywhere still runs endTeardown and comes back as Err',
      () async {
        when(() => accountRepo.deleteAccountDir())
            .thenThrow(Exception('delete boom'));

        final result = await usecase.execute();

        expect(result, isA<Err<void, SilentFailure>>());
        verifyNever(() => configRepo.delete());
        verify(() => accountRepo.endTeardown()).called(1);
      },
    );
  });

  group('RevokeSpWalletUsecase ownership', () {
    test(
      'a view without the owner seed succeeds and destroys nothing',
      () async {
        final account = FakeSpAccountRepository(accountDir: true);
        final configs = FakeSpBackendConfigRepository();
        await configs.saveOwned(spBackendConfig(), testSpOwner);
        final revoke = RevokeSpWalletUsecase(
          repository: account,
          files: account,
          configRepository: configs,
          instances: resolveSpInstances(
            configs,
            view: FakeSilentViewScope(seeds: {}, legacy: false),
          ),
          guard: SpSessionGuard(),
        );

        final result = await revoke.execute();

        expect(result, isA<Ok<void, SilentFailure>>());
        expect(account.sentinel, isFalse);
        expect(account.accountDir, isTrue);
        expect(account.hasSession, isTrue);
        expect(configs.deleteCount, 0);
        expect(configs.owner, testSpOwner);
      },
    );

    test('a legacy instance seen from another view is kept', () async {
      final account = FakeSpAccountRepository(accountDir: true);
      final configs = FakeSpBackendConfigRepository();
      await configs.save(spBackendConfig());
      final revoke = RevokeSpWalletUsecase(
        repository: account,
        files: account,
        configRepository: configs,
        instances: resolveSpInstances(
          configs,
          view: FakeSilentViewScope(legacy: false),
        ),
        guard: SpSessionGuard(),
      );

      expect(await revoke.execute(), isA<Ok<void, SilentFailure>>());
      expect(account.accountDir, isTrue);
      expect(configs.deleteCount, 0);
      expect(configs.owner, isNull);
    });

    test('an unreadable view refuses the revoke', () async {
      final account = FakeSpAccountRepository(accountDir: true);
      final configs = FakeSpBackendConfigRepository();
      await configs.saveOwned(spBackendConfig(), testSpOwner);
      final revoke = RevokeSpWalletUsecase(
        repository: account,
        files: account,
        configRepository: configs,
        instances: resolveSpInstances(
          configs,
          view: FakeSilentViewScope()..failReads = true,
        ),
        guard: SpSessionGuard(),
      );

      expect((await revoke.execute() as Err).failure, isA<SilentUnexpected>());
      expect(account.accountDir, isTrue);
      expect(configs.deleteCount, 0);
    });
  });

  group('RevokeSpWalletUsecase residue without a readable owner', () {
    RevokeSpWalletUsecase build(
      FakeSpAccountRepository account,
      FakeSpBackendConfigRepository configs,
      FakeSilentViewScope view,
    ) => RevokeSpWalletUsecase(
      repository: account,
      files: account,
      configRepository: configs,
      instances: resolveSpInstances(configs, view: view),
      guard: SpSessionGuard(),
    );

    test('an unreadable config in the legacy view keeps every file', () async {
      final account = FakeSpAccountRepository(accountDir: true);
      final configs = FakeSpBackendConfigRepository()..failFetch = true;

      final result = await build(
        account,
        configs,
        FakeSilentViewScope(),
      ).execute();

      expect(result, isA<Ok<void, SilentFailure>>());
      expect(account.accountDir, isTrue);
      expect(account.sentinel, isFalse);
      expect(account.orphanBackupDeletes, 0);
      expect(configs.deleteCount, 0);
    });

    for (final legacy in [true, false]) {
      test(
        'a missing config with files left keeps them (legacy: $legacy)',
        () async {
          final account = FakeSpAccountRepository(accountDir: true);
          final configs = FakeSpBackendConfigRepository();

          final result = await build(
            account,
            configs,
            FakeSilentViewScope(legacy: legacy),
          ).execute();

          expect(result, isA<Ok<void, SilentFailure>>());
          expect(account.accountDir, isTrue);
          expect(account.sentinel, isFalse);
          expect(account.orphanBackupDeletes, 0);
          expect(configs.deleteCount, 0);
        },
      );
    }
  });

  group('RevokeSpWalletUsecase view change while waiting', () {
    test(
      'a revoke asked by a non-owner view never runs with the next view rights',
      () async {
        final account = FakeSpAccountRepository(accountDir: true);
        final configs = FakeSpBackendConfigRepository();
        await configs.saveOwned(spBackendConfig(), testSpOwner);
        final view = FakeSilentViewScope(seeds: {}, legacy: false);
        final guard = SpSessionGuard();
        final revoke = RevokeSpWalletUsecase(
          repository: account,
          files: account,
          configRepository: configs,
          instances: resolveSpInstances(configs, view: view),
          guard: guard,
        );
        final held = Completer<void>();
        final holding = guard.exclusive(() => held.future);

        final pending = revoke.execute();
        // The owner view becomes active while the revoke waits for the guard.
        view.seeds = {testSpOwner};
        configs.invalidateSetUpNow();
        held.complete();
        await holding;
        final result = await pending;

        expect((result as Err).failure, isA<SilentUnexpected>());
        expect(account.accountDir, isTrue);
        expect(account.sentinel, isFalse);
        expect(account.orphanBackupDeletes, 0);
        expect(account.hasSession, isTrue);
        expect(configs.deleteCount, 0);
        expect(configs.owner, testSpOwner);
      },
    );
  });
}
