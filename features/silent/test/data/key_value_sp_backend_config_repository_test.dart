import 'package:silent/src/data/key_value_sp_backend_config_repository.dart';
import 'package:silent/src/domain/entities/sp_backend_config.dart';
import 'package:silent/src/domain/repositories/sp_backend_config_repository.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:secrets/testing.dart';
import 'package:primitives/primitives.dart';

import '../sp_fakes.dart';

void main() {
  group('KeyValueSpBackendConfigRepository storage boundary', () {
    KeyValueSpBackendConfigRepository build(
      FakeSecureStoragePlatform storage,
    ) => KeyValueSpBackendConfigRepository(storage: spKeychain(storage));

    SpBackendConfig config() => SpBackendConfig(
      network: BitcoinNetwork.regtest,
      blindbitUrl: 'http://blindbit.example',
      electrumUrl: 'tcp://electrum.example:50001',
    );

    test('fetch returns Err when the storage read throws', () async {
      final result = await build(
        FakeSecureStoragePlatform(locked: true, writesFail: true),
      ).fetch();

      final failure = (result as Err<SpBackendConfig?, SilentFailure>).failure;
      expect(failure, isA<SilentUnexpected>());
      expect(failure.logMessage, contains('SP backend config read failed'));
    });

    test('saveOwned returns Err when the storage write throws', () async {
      final result = await build(
        FakeSecureStoragePlatform(locked: true, writesFail: true),
      ).saveOwned(config(), Fingerprint('73c5da0a'));

      final failure = (result as Err<void, SilentFailure>).failure;
      expect(failure, isA<SilentUnexpected>());
      expect(failure.logMessage, contains('SP backend config save failed'));
    });

    test('save returns Err when the owner to keep cannot be read', () async {
      // Writing without it would drop the owner of the stored instance.
      final result = await build(
        FakeSecureStoragePlatform(locked: true, writesFail: true),
      ).save(config());

      final failure = (result as Err<void, SilentFailure>).failure;
      expect(failure, isA<SilentUnexpected>());
      expect(failure.logMessage, contains('SP backend config read failed'));
    });

    test('delete returns Err when the storage delete throws', () async {
      final result = await build(
        FakeSecureStoragePlatform(locked: true, writesFail: true),
      ).delete();

      final failure = (result as Err<void, SilentFailure>).failure;
      expect(failure, isA<SilentUnexpected>());
      expect(failure.logMessage, contains('SP backend config delete failed'));
    });

    test('fetch reports corrupt stored json as SilentConfigInvalid', () async {
      final storage = FakeSecureStoragePlatform();
      storage.entries['sp_backend_config'] = 'not json';

      final result = await build(storage).fetch();

      final failure = (result as Err<SpBackendConfig?, SilentFailure>).failure;
      expect(failure, isA<SilentConfigInvalid>());
    });

    test('fetchOrNull folds a corrupt config to absent but keeps a read '
        'failure as Err', () async {
      // Setup overwrites a corrupt config, so it reads as absent. A keystore
      // that cannot be read is not the same as "no wallet".
      final storage = FakeSecureStoragePlatform();
      storage.entries['sp_backend_config'] = 'not json';

      expect(
        (await build(storage).fetchOrNull()
                as Ok<SpBackendConfig?, SilentFailure>)
            .value,
        isNull,
      );
      expect(
        await build(FakeSecureStoragePlatform(locked: true, writesFail: true))
            .fetchOrNull(),
        isA<Err<SpBackendConfig?, SilentFailure>>(),
      );
    });

    test('save then fetch round-trips the config', () async {
      final repo = build(FakeSecureStoragePlatform());

      expect(await repo.save(config()), isA<Ok<void, SilentFailure>>());
      final result = await repo.fetch();

      expect((result as Ok<SpBackendConfig?, SilentFailure>).value, config());
    });
  });

  group('KeyValueSpBackendConfigRepository owner', () {
    final owner = Fingerprint('73c5da0a');
    final other = Fingerprint('0badc0de');
    SpBackendConfig config() => SpBackendConfig(
      network: BitcoinNetwork.regtest,
      blindbitUrl: 'http://blindbit.example',
      electrumUrl: 'tcp://electrum.example:50001',
    );
    KeyValueSpBackendConfigRepository build(
      FakeSecureStoragePlatform storage,
    ) => KeyValueSpBackendConfigRepository(storage: spKeychain(storage));

    Future<SpStoredBackend?> stored(
      KeyValueSpBackendConfigRepository repo,
    ) async =>
        (await repo.fetchStored() as Ok<SpStoredBackend?, SilentFailure>).value;

    test('saveOwned round-trips the owner', () async {
      final repo = build(FakeSecureStoragePlatform());

      expect(
        await repo.saveOwned(config(), owner),
        isA<Ok<void, SilentFailure>>(),
      );

      expect(await stored(repo), (
        config: config(),
        owner: owner,
        revoked: false,
      ));
    });

    test('a record written before owners reads with no owner', () async {
      final storage = FakeSecureStoragePlatform();
      final repo = build(storage);
      await repo.save(config());

      expect(storage.entries['sp_backend_config'], isNot(contains('owner')));
      expect(await stored(repo), (
        config: config(),
        owner: null,
        revoked: false,
      ));
    });

    test('save keeps the stored owner', () async {
      final repo = build(FakeSecureStoragePlatform());
      await repo.saveOwned(config(), owner);
      final changed = SpBackendConfig(
        network: BitcoinNetwork.regtest,
        blindbitUrl: 'http://blindbit.other',
        electrumUrl: 'tcp://electrum.example:50001',
      );

      expect(await repo.save(changed), isA<Ok<void, SilentFailure>>());

      expect(await stored(repo), (
        config: changed,
        owner: owner,
        revoked: false,
      ));
    });

    test('claim records an owner only while there is none', () async {
      final repo = build(FakeSecureStoragePlatform());
      await repo.save(config());

      expect(
        (await repo.claim(owner, stillProvable: () async => true) as Ok).value,
        isTrue,
      );
      expect(
        (await repo.claim(other, stillProvable: () async => true) as Ok).value,
        isFalse,
      );

      expect(await stored(repo), (
        config: config(),
        owner: owner,
        revoked: false,
      ));
    });

    test('claim writes nothing once the owner is no longer provable', () async {
      final repo = build(FakeSecureStoragePlatform());
      await repo.save(config());

      final claimed = await repo.claim(owner, stillProvable: () async => false);

      expect((claimed as Ok).value, isFalse);
      expect(await stored(repo), (
        config: config(),
        owner: null,
        revoked: false,
      ));
    });

    test(
      'a revoke mark persists until a new owner replaces the record',
      () async {
        final repo = build(FakeSecureStoragePlatform());
        await repo.saveOwned(config(), owner);

        expect((await repo.markRevoked() as Ok).value, isTrue);
        expect(await stored(repo), (
          config: config(),
          owner: owner,
          revoked: true,
        ));
        await repo.save(config());
        expect((await stored(repo))?.revoked, isTrue, reason: 'save keeps it');
        await repo.saveOwned(config(), other);
        expect(await stored(repo), (
          config: config(),
          owner: other,
          revoked: false,
        ));
      },
    );

    test('claim never brings back a deleted record', () async {
      final repo = build(FakeSecureStoragePlatform());
      await repo.save(config());

      final deleted = repo.delete();
      final claimed = repo.claim(owner, stillProvable: () async => true);
      await deleted;

      expect((await claimed as Ok).value, isFalse);
      expect(await stored(repo), isNull);
    });

    test('a malformed owner makes the record unreadable', () async {
      final storage = FakeSecureStoragePlatform();
      final repo = build(storage);
      await repo.saveOwned(config(), owner);
      storage.entries['sp_backend_config'] = storage
          .entries['sp_backend_config']!
          .replaceAll(owner.hex, 'not-a-fingerprint');

      final result = await repo.fetchStored();

      expect(
        (result as Err<SpStoredBackend?, SilentFailure>).failure,
        isA<SilentConfigInvalid>(),
      );
      expect(
        (await repo.claim(other, stillProvable: () async => true) as Ok).value,
        isFalse,
      );
    });
  });
}
