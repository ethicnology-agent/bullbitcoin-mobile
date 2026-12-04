import 'dart:io';
import 'dart:typed_data';

import 'package:bbx_api/bbx_api_testing.dart';
import 'package:dio/dio.dart';

import 'package:exchange/exchange.dart' show ExchangeNotAuthenticatedFailure;
import 'package:exchange/migration.dart';
import 'package:exchange/setup.dart';
import 'package:exchange/src/data/storage/exchange_credential_import.dart'
    show exchangeCredentialImportForTesting;
import 'package:exchange/src/data/storage/exchange_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legacy_storage/coordination.dart';
import 'package:legacy_storage/legacy_storage.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/custody.dart';
import 'package:secrets/migration.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/testing.dart';
import 'package:sqlite3/sqlite3.dart';

T _value<T, F extends Failure>(Result<T, F> result) => switch (result) {
  Ok(:final value) => value,
  Err() => fail('operation failed'),
};

final class _EmptyOrders implements HttpClientAdapter {
  final endpoints = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    endpoints.add(options.uri.host);
    return ResponseBody.fromString(
      '{"result":{"elements":[]}}',
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

final class _NativeStores implements NativeStoreRelease {
  final released = <String>[];

  @override
  Future<Result<void, Failure>> release(
    String walletId,
    String network, {
    required Future<bool> Function() stillReleased,
  }) async {
    expect(await stillReleased(), isTrue);
    released.add(walletId);
    return const Ok(null);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late Secrets secrets;
  late FakeSecureStoragePlatform keystore;
  late NativeFileGate gate;
  late File destination;
  late File source;
  late ExchangeCredentialImport participant;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('exchange-import-');
    keystore = FakeSecureStoragePlatform().install();
    secrets = Secrets(
      authority: unlockedSessionAuthority(),
      scratchDirectory: () async => directory.path,
    );
    gate = NativeFileGate(File('${directory.path}/lifecycle.lock'));
    destination = File('${directory.path}/exchange.sqlite');
    source = File('${directory.path}/legacy.sqlite');
    participant = exchangeCredentialImportForTesting(
      file: destination,
      secrets: secrets,
    );
  });

  tearDown(() async {
    await LifecycleAdmission.retryQuarantined();
    await directory.delete(recursive: true);
  });

  Future<ExclusiveAdmission> exclusive() async =>
      await gate.acquire(exclusive: true, timeout: Duration.zero)
          as ExclusiveAdmission;

  test('a residual keychain record never blocks a fresh install', () async {
    _value(await LegacyExchangeKeychainFixture().write('', isTestnet: true));
    _value(
      await LegacyExchangeKeychainFixture().write(
        '{"key":"old"}',
        isTestnet: false,
      ),
    );
    final lease = await exclusive();
    try {
      // The keychain is not consulted, even when it is locked.
      keystore.locked = true;
      final readsBefore = keystore.reads;
      expect(
        await participant.verifyInitialSource(
          lease,
          legacySqlitePresent: false,
        ),
        isA<Ok<void, LegacyImportFailure>>(),
      );
      expect(keystore.reads, readsBefore);
      keystore.locked = false;
      final owner = _value(await participant.prepare(lease, OwnerOrigin.fresh));
      expect(await owner.initializeFresh(), isA<Ok>());
      expect(_value(await owner.receipt()), OwnerReadiness.initialized);
      _value(await owner.close());
    } finally {
      await lease.close();
    }
    expect(
      _value(await LegacyExchangeKeychainFixture().read(isTestnet: false)),
      '{"key":"old"}',
    );
    expect(
      _value(await LegacyExchangeKeychainFixture().read(isTestnet: true)),
      '',
    );
  });

  test(
    'imports exact rows and does not reimport after a committed receipt',
    () async {
      final opaqueRecord = String.fromCharCode(123);
      _value(
        await LegacyExchangeKeychainFixture().write(
          opaqueRecord,
          isTestnet: false,
        ),
      );
      _value(await LegacyExchangeKeychainFixture().write('', isTestnet: true));
      final legacy = sqlite3.open(source.path);
      try {
        legacy.userVersion = 16;
        legacy.execute('''
        CREATE TABLE settings (
          id INTEGER PRIMARY KEY,
          exchange_testnet_basic_auth_username TEXT,
          exchange_testnet_basic_auth_password TEXT
        );
        INSERT INTO settings VALUES (1, NULL, 'one'), (2, NULL, ''), (7, '', NULL);
      ''');
      } finally {
        legacy.close();
      }

      final initialSourceBytes = await source.readAsBytes();
      final lease = await exclusive();
      try {
        final owner = _value(
          await participant.prepare(lease, OwnerOrigin.legacy),
        );
        _value(await owner.importLegacy(LegacySource(source, 16)));
        expect(_value(await owner.receipt()), OwnerReadiness.imported);
        _value(await owner.close());

        final reopened = _value(
          await participant.prepare(lease, OwnerOrigin.legacy),
        );
        final readsBefore = keystore.reads;
        _value(await reopened.importLegacy(LegacySource(source, 16)));
        expect(keystore.reads, readsBefore);
        _value(await reopened.close());
      } finally {
        await lease.close();
      }

      final runtime = await gate.acquire(
        exclusive: false,
        timeout: Duration.zero,
      ) as RuntimeAdmission;
      try {
        expect(
          _value(await participant.inspect(runtime)),
          OwnerReadiness.imported,
        );
        final store = _value(
          await ExchangeStore.openForTesting(
            file: destination,
            admission: runtime,
            keys: secrets.databaseKeys(module: 'exchange'),
            existing: true,
          ),
        );
        final api = await store.database
            .customSelect(
              'SELECT encoded_record, account_ids, has_unattributed_history '
              'FROM exchange_api_credentials ORDER BY environment',
            )
            .get();
        expect(api.length, 2);
        expect(api.map((row) => row.read<String>('account_ids')), ['[]', '[]']);
        expect(api.map((row) => row.read<bool>('has_unattributed_history')), [
          true,
          true,
        ]);
        expect(api[0].data['encoded_record'] == opaqueRecord, isTrue);
        expect(api[1].data['encoded_record'] == '', isTrue);
        final settings = await store.database
            .customSelect(
              'SELECT settings_id, username, password FROM exchange_basic_auth ORDER BY settings_id',
            )
            .get();
        expect(settings.map((row) => row.read<int>('settings_id')), [1, 2, 7]);
        expect(settings.first.data['username'], isNull);
        expect(settings.first.data['password'], 'one');
        expect(settings[1].data['username'], isNull);
        expect(settings[1].data['password'], '');
        expect(settings.last.data['username'] == '', isTrue);
        expect(settings.last.data['password'] == null, isTrue);
      } finally {
        await runtime.close();
      }
      expect(await source.readAsBytes(), initialSourceBytes);
      expect(
        _value(await LegacyExchangeKeychainFixture().read(isTestnet: false)) ==
            opaqueRecord,
        isTrue,
      );
      expect(
        _value(await LegacyExchangeKeychainFixture().read(isTestnet: true)) ==
            '',
        isTrue,
      );
    },
  );

  for (final (name, userId, importedKey, fresh, kept) in [
    (
      'unattributed history keeps custody after sign-in as B',
      'account-b',
      false,
      false,
      true,
    ),
    (
      'unattributed history keeps custody after sign-in as A',
      'account-a',
      false,
      false,
      true,
    ),
    (
      'imported A keeps custody after signing out and signing in as B',
      'account-b',
      true,
      false,
      true,
    ),
    (
      'imported A clears custody after signing out and signing in as A',
      'account-a',
      true,
      false,
      false,
    ),
    (
      'fresh installation with only B clears custody',
      'account-b',
      false,
      true,
      false,
    ),
  ]) {
    test(name, () async {
      final legacyKeys = LegacyExchangeKeychainFixture();
      _value(
        await legacyKeys.write(
          '{"key":"legacy-fixture","userId":"account-a","isActive":true}',
          isTestnet: false,
        ),
      );
      if (!importedKey) _value(await legacyKeys.delete(isTestnet: false));
      final legacy = sqlite3.open(source.path);
      try {
        legacy.userVersion = 16;
        legacy.execute('''
        CREATE TABLE settings (
          id INTEGER PRIMARY KEY,
          exchange_testnet_basic_auth_username TEXT,
          exchange_testnet_basic_auth_password TEXT
        );
        INSERT INTO settings VALUES (1, NULL, NULL);
      ''');
      } finally {
        legacy.close();
      }

      final authority = unlockedSessionAuthority();
      final custody = Secrets(
        authority: authority,
        scratchDirectory: () async => directory.path,
      );
      final seed = _value(await custody.generate()).id;
      final backups = FakeInventoryBackups(verified: {seed});
      final inventoryFile = File('${directory.path}/inventory.sqlite');
      final lease = await exclusive();
      try {
        final owner = _value(
          await participant.prepare(
            lease,
            fresh ? OwnerOrigin.fresh : OwnerOrigin.legacy,
          ),
        );
        _value(
          fresh
              ? await owner.initializeFresh()
              : await owner.importLegacy(LegacySource(source, 16)),
        );
        _value(await owner.close());
        final inventoryOwner = _value(
          await SecretsImport(file: inventoryFile)
              .prepare(lease, OwnerOrigin.fresh),
        );
        _value(await inventoryOwner.initializeFresh());
        _value(await inventoryOwner.close());
      } finally {
        await lease.close();
      }

      final runtime = await gate.acquire(
        exclusive: false,
        timeout: Duration.zero,
      ) as RuntimeAdmission;
      try {
        final storage = _value(
          await ExchangeCredentialStorage.openForTesting(
            file: destination,
            admission: runtime,
            keys: secrets.databaseKeys(module: 'exchange'),
          ),
        );
        final credentials = ExchangeCredentials.open(storage);
        if (importedKey) {
          expect(
            _value(await credentials.readActiveApiKey(isTestnet: false)),
            'legacy-fixture',
          );
          _value(await credentials.deleteApiKey(isTestnet: false));
        }
        expect(await storage.readApiKeyRecord(isTestnet: false), isNull);
        final inventory = _value(
          await SecretsInventory.open(
            file: inventoryFile,
            admission: runtime,
            authority: authority,
            backupVerification: backups,
          ),
        );
        try {
          final session =
              inventory.foregroundSession.capture() ??
              fail('Expected an open session');
          final http = _EmptyOrders();
          final orders = ExchangeCustodyOrders.open(
            storage,
            openClient: (endpoint, readKey) => bbxForTesting(
              endpoint: endpoint.toString(),
              adapter: http,
              readActiveApiKey: readKey,
            ),
          );
          if (!fresh) {
            expect(
              await orders.hasPendingOrders({NetworkEnv.mainnet}),
              isA<Err>().having(
                (result) => result.failure,
                'failure',
                isA<ExchangeNotAuthenticatedFailure>(),
              ),
            );
          }
          expect(
            await orders.hasPendingOrders({NetworkEnv.regtest}),
            isA<Ok>().having((result) => result.value, 'pending', isFalse),
          );
          expect(http.endpoints, isEmpty);
          final wallet = RegisteredWallet(
            id: 'mainnet-wallet',
            secretFingerprint: seed.hex,
            masterFingerprint: seed.hex,
            signer: 'local',
            network: BitcoinNetwork.mainnet.persistenceCode,
            xpub: 'public-key-fixture',
            externalDescriptor: 'wpkh(public-key-fixture/0/*)',
            internalDescriptor: 'wpkh(public-key-fixture/1/*)',
            label: null,
            birthday: null,
            isDefault: false,
          );
          _value(await inventory.registerProvedWalletForTesting(wallet));
          final nativeStores = _NativeStores();
          final dependencies = InstallationCustodyDependencies(
            walletsForSeed: inventory.recoveryWalletIdsForSeed,
            networksForSeed: inventory.recoveryNetworksForSeed,
            silent: (_) async => CustodyHold.none,
            swaps: (_) async => CustodyHold.none,
            payjoin: (_) async => const Ok(false),
            arkFunding: () =>
                (_) async => const Ok(false),
            arkRemainsUnprovisioned: () async => false,
            exchange: orders.hasPendingOrders,
          );
          final references = SeedReferences.forInventory(
            inventory,
            admission: SqliteParentCustodyAdmission(
              directory: () async => directory.path,
              mayCreate: true,
            ),
            backupVerification: backups,
            dependencies: dependencies,
            nativeStores: nativeStores,
          );
          final view =
              inventory.viewScope.capture() ?? fail('Expected an open view');
          expect(_value(await view.holdsSeed(seed)), isTrue);
          _value(await inventory.removeWallet(wallet.id, session: session));
          if (!fresh) {
            _value(await references.completeDeletions(custody));
            expect(_value(await secrets.exists(seed)), isTrue);
            expect(nativeStores.released, isEmpty);
            expect(http.endpoints, isEmpty);
          }
          expect(_value(await view.holdsSeed(seed)), isFalse);
          final credential = _value(
            ExchangeApiKey.create(
              id: 'fixture',
              key: 'custody-fixture',
              name: 'fixture',
              userId: userId,
              isActive: true,
              createdAt: 1,
              updatedAt: 1,
            ),
          );
          _value(await credentials.saveApiKey(credential, isTestnet: false));
          expect(
            _value(await credentials.readActiveApiKey(isTestnet: false)),
            credential.key,
          );
          _value(await references.completeDeletions(custody));
          expect(_value(await secrets.exists(seed)), kept);
          expect(nativeStores.released, kept ? isEmpty : contains(wallet.id));
          expect(http.endpoints, kept ? isEmpty : isNotEmpty);

          if (!fresh) {
            expect(
              await orders.hasPendingOrders({NetworkEnv.testnet}),
              isA<Err>().having(
                (result) => result.failure,
                'failure',
                isA<ExchangeNotAuthenticatedFailure>(),
              ),
            );
          }
        } finally {
          await inventory.close();
        }
      } finally {
        await runtime.close();
      }
    });
  }

  // D103: a lone API key under a marker kept from a fresh install is ignored.
  test('a kept fresh marker imports the Settings rows but not the keychain '
      'record', () async {
    _value(
      await LegacyExchangeKeychainFixture().write(
        '{"key":"old"}',
        isTestnet: false,
      ),
    );
    final legacy = sqlite3.open(source.path);
    try {
      legacy.userVersion = 16;
      legacy.execute('''
        CREATE TABLE settings (
          id INTEGER PRIMARY KEY,
          exchange_testnet_basic_auth_username TEXT,
          exchange_testnet_basic_auth_password TEXT
        );
        INSERT INTO settings VALUES (1, 'user', 'secret');
      ''');
    } finally {
      legacy.close();
    }
    final lease = await exclusive();
    try {
      final owner = _value(
        await participant.prepare(lease, OwnerOrigin.legacy),
      );
      // The opened store needs no keystore; a read here would be the key.
      keystore.locked = true;
      final readsBefore = keystore.reads;
      expect(
        await owner.importLegacy(LegacySource(source, 16, initialFresh: true)),
        isA<Ok<void, LegacyImportFailure>>(),
      );
      expect(keystore.reads, readsBefore);
      expect(_value(await owner.receipt()), OwnerReadiness.imported);
      keystore.locked = false;
      _value(await owner.close());
    } finally {
      await lease.close();
    }
    expect(
      _value(await LegacyExchangeKeychainFixture().read(isTestnet: false)),
      '{"key":"old"}',
    );
  });

  for (final rows in [
    '',
    "INSERT INTO settings VALUES (2, NULL, ''), (7, '', NULL);",
  ]) {
    test('refuses settings without id 1: $rows', () async {
      final legacy = sqlite3.open(source.path);
      try {
        legacy.userVersion = 16;
        legacy.execute('''
          CREATE TABLE settings (
            id INTEGER PRIMARY KEY,
            exchange_testnet_basic_auth_username TEXT,
            exchange_testnet_basic_auth_password TEXT
          );
          $rows
        ''');
      } finally {
        legacy.close();
      }
      final before = await source.readAsBytes();
      final lease = await exclusive();
      try {
        final owner = _value(
          await participant.prepare(lease, OwnerOrigin.legacy),
        );
        expect(
          await owner.importLegacy(LegacySource(source, 16)),
          isA<Err<void, LegacyImportFailure>>(),
        );
        expect(_value(await owner.receipt()), OwnerReadiness.pending);
        _value(await owner.close());
        final store = _value(
          await ExchangeStore.openForTesting(
            file: destination,
            admission: lease,
            keys: secrets.databaseKeys(module: 'exchange'),
            existing: true,
          ),
        );
        expect(
          await store.database
              .customSelect('SELECT * FROM exchange_api_credentials')
              .get(),
          isEmpty,
        );
        expect(
          await store.database
              .customSelect('SELECT * FROM exchange_basic_auth')
              .get(),
          isEmpty,
        );
        await store.handle.close();
      } finally {
        await lease.close();
      }
      expect(await source.readAsBytes(), before);
    });
  }

  test(
    'incomplete historical schema does not leave a receipt or rows',
    () async {
      final legacy = sqlite3.open(source.path);
      try {
        legacy.userVersion = 16;
        legacy.execute('CREATE TABLE settings (id INTEGER PRIMARY KEY)');
      } finally {
        legacy.close();
      }
      final lease = await exclusive();
      try {
        final owner = _value(
          await participant.prepare(lease, OwnerOrigin.legacy),
        );
        expect(
          await owner.importLegacy(LegacySource(source, 16)),
          isA<Err<void, LegacyImportFailure>>(),
        );
        expect(_value(await owner.receipt()), OwnerReadiness.pending);
        _value(await owner.close());
        final store = _value(
          await ExchangeStore.openForTesting(
            file: destination,
            admission: lease,
            keys: secrets.databaseKeys(module: 'exchange'),
            existing: true,
          ),
        );
        expect(
          await store.database
              .customSelect('SELECT 1 FROM exchange_api_credentials LIMIT 1')
              .get(),
          isEmpty,
        );
        expect(
          await store.database
              .customSelect('SELECT 1 FROM exchange_basic_auth LIMIT 1')
              .get(),
          isEmpty,
        );
      } finally {
        await lease.close();
      }
    },
  );
}
