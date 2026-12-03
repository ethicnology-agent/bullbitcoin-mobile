import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart' show Failure, Ok, Err;
import 'package:secrets/ark_renewal.dart';
import 'package:secrets/secrets.dart' show DatabaseNotReady;
import 'package:secrets/src/data/inventory_store.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

/// Files written before `last_view_id` existed (schema v1 at the WS2 head)
/// open as they are: the column is added once, guarded, with no reset.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;

  setUp(() async => fixture = await ViewFixture.create());
  tearDown(() async => fixture.close());

  Future<SecretsInventory> open() async => ok(
    await SecretsInventory.open(
      file: fixture.file,
      admission: fixture.admission,
      authority: SessionAuthority(),
    ),
  );

  test('a v1 file without the column opens, keeps its PIN, counter and '
      'receipt, and adapts once', () async {
    var inventory = await open();
    ok(await inventory.setCredential('582039'));
    expect(ok(await inventory.authenticate('0000')).views, isNull);
    expect(ok(await inventory.authenticate('0000')).views, isNull);
    await inventory.close();
    // The shape the previous build wrote.
    await fixture.sql(['ALTER TABLE access_state DROP COLUMN last_view_id']);

    inventory = await open();
    expect(ok(await inventory.accessStatus()).failedAttempts, 2);
    final refused = ok(await inventory.authenticate('0000'));
    expect(refused.views, isNull);
    expect(refused.attempt.failedAttempts, 3);
    final accepted = ok(await inventory.authenticate('582039'));
    expect(accepted.views, isNotNull);
    await inventory.close();

    inventory = await open();
    expect(ok(await inventory.isProtected()), isTrue);
    await inventory.close();
  });

  test('adapting twice changes nothing', () async {
    final inventory = await open();
    await inventory.close();
    await fixture.sql(['ALTER TABLE access_state DROP COLUMN last_view_id']);
    for (var i = 0; i < 2; i++) {
      final again = await open();
      ok(await again.accessStatus());
      await again.close();
    }
    final remembered = await fixture.lastView(await open());
    expect(remembered, 'all', reason: 'the opening wrote its memory once');
  });

  test('only the foreground adapts: a worker refuses the earlier shape and '
      'writes nothing', () async {
    await fixture.sql(['ALTER TABLE access_state DROP COLUMN last_view_id']);
    expect(await fixture.hasLastViewColumn(), isFalse);

    for (final worker in [
      () => BackgroundWalletDescriptors.open(
        file: fixture.file,
        admission: fixture.admission,
      ),
      () => ArkBackgroundAccess.open(
        file: fixture.file,
        admission: fixture.admission,
      ),
      () => ArkRenewalSecrets.open(
        file: fixture.file,
        admission: fixture.admission,
      ),
    ]) {
      final result = await worker();
      expect(
        (result as Err).failure,
        isA<DatabaseNotReady>(),
        reason: 'the app has not migrated this file yet',
      );
    }
    expect(await fixture.hasLastViewColumn(), isFalse);

    final foreground = await open();
    expect(await fixture.hasLastViewColumn(), isTrue);
    await foreground.close();

    final background = await BackgroundWalletDescriptors.open(
      file: fixture.file,
      admission: fixture.admission,
    );
    expect(background, isA<Ok>());
    await (background as Ok<BackgroundWalletDescriptors, Failure>).value
        .close();
  });

  test('two foreground adaptations at once both succeed and add the column '
      'once', () async {
    await fixture.sql(['ALTER TABLE access_state DROP COLUMN last_view_id']);
    final both = await Future.wait([
      InventoryStore.open(
        fixture.file,
        fixture.admission,
        existing: true,
        adaptEarlyV1: true,
      ),
      InventoryStore.open(
        fixture.file,
        fixture.admission,
        existing: true,
        adaptEarlyV1: true,
      ),
    ]);
    for (final result in both) {
      expect(result, isA<Ok>());
      await (result as Ok<InventoryStore, Failure>).value.close();
    }
    expect(await fixture.hasLastViewColumn(), isTrue);
  });

  Future<int?> mirageActive() async {
    final opened = await InventoryStore.open(
      fixture.file,
      fixture.admission,
      existing: true,
    );
    final store = (opened as Ok<InventoryStore, Failure>).value;
    try {
      final column = await store.database
          .customSelect(
            "SELECT 1 FROM pragma_table_info('access_state') "
            "WHERE name = 'mirage_active'",
          )
          .get();
      if (column.isEmpty) return null;
      return (await store.database
              .customSelect('SELECT mirage_active AS m FROM access_state')
              .getSingle())
          .read<int>('m');
    } finally {
      await store.close();
    }
  }

  Future<void> adaptInForeground() async {
    final opened = await InventoryStore.open(
      fixture.file,
      fixture.admission,
      existing: true,
      adaptEarlyV1: true,
    );
    await (opened as Ok<InventoryStore, Failure>).value.close();
  }

  test('a v1 file without mirage_active adapts once, off, and keeps its '
      'PIN', () async {
    final inventory = await open();
    ok(await inventory.setCredential('582039'));
    await inventory.close();
    await fixture.sql(['ALTER TABLE access_state DROP COLUMN mirage_active']);
    expect(await mirageActive(), isNull);

    final reopened = await open();
    expect(ok(await reopened.unlock('582039')).accepted, isTrue);
    await reopened.close();
    expect(await mirageActive(), 0);
  });

  test('a v1 file whose views hold two protections adapts as Mirage, '
      'once', () async {
    final inventory = await open();
    ok(await inventory.setCredential('582039'));
    await inventory.close();
    await fixture.sql([
      "INSERT INTO views (id, name, background_enabled, credential_id) "
          "SELECT 'b', 'Bravo', 1, credential_id FROM views WHERE id = 'all'",
      'ALTER TABLE access_state DROP COLUMN mirage_active',
    ]);
    await adaptInForeground();
    expect(await mirageActive(), 1);
    // A second adaptation finds the column and changes nothing.
    await fixture.sql(['UPDATE views SET credential_id = NULL']);
    await adaptInForeground();
    expect(await mirageActive(), 1);
  });

  test('a worker refuses a file without mirage_active until the foreground '
      'adapts it', () async {
    await fixture.sql(['ALTER TABLE access_state DROP COLUMN mirage_active']);
    final refused = await BackgroundWalletDescriptors.open(
      file: fixture.file,
      admission: fixture.admission,
    );
    expect((refused as Err).failure, isA<DatabaseNotReady>());
    expect(await mirageActive(), isNull);

    await adaptInForeground();
    final background = await BackgroundWalletDescriptors.open(
      file: fixture.file,
      admission: fixture.admission,
    );
    expect(background, isA<Ok>());
    await (background as Ok<BackgroundWalletDescriptors, Failure>).value
        .close();
  });

  test('a v1 file without decay_boot_ms keeps its counter and gains the '
      'column from the foreground only', () async {
    final inventory = await open();
    ok(await inventory.setCredential('582039'));
    ok(await inventory.authenticate('000000'));
    await inventory.close();
    await fixture.sql(['ALTER TABLE access_state DROP COLUMN decay_boot_ms']);
    final refused = await BackgroundWalletDescriptors.open(
      file: fixture.file,
      admission: fixture.admission,
    );
    expect((refused as Err).failure, isA<DatabaseNotReady>());

    final reopened = await open();
    expect(ok(await reopened.accessStatus()).failedAttempts, 1);
    await reopened.close();
    final background = await BackgroundWalletDescriptors.open(
      file: fixture.file,
      admission: fixture.admission,
    );
    expect(background, isA<Ok>());
    await (background as Ok<BackgroundWalletDescriptors, Failure>).value
        .close();
  });

  test('a v1 file without the earned-wait columns gains them from the '
      'foreground only', () async {
    final inventory = await open();
    ok(await inventory.setCredential('582039'));
    await inventory.close();
    await fixture.sql([
      'ALTER TABLE access_state DROP COLUMN cooldown_ms',
      'ALTER TABLE access_state DROP COLUMN cooldown_boot_ms',
    ]);
    final refused = await BackgroundWalletDescriptors.open(
      file: fixture.file,
      admission: fixture.admission,
    );
    expect((refused as Err).failure, isA<DatabaseNotReady>());
    final reopened = await open();
    expect(ok(await reopened.unlock('582039')).accepted, isTrue);
    await reopened.close();
    final background = await BackgroundWalletDescriptors.open(
      file: fixture.file,
      admission: fixture.admission,
    );
    expect(background, isA<Ok>());
    await (background as Ok<BackgroundWalletDescriptors, Failure>).value
        .close();
  });

  test('a v1 file without the boot identifiers gains them from the '
      'foreground only', () async {
    final inventory = await open();
    ok(await inventory.setCredential('582039'));
    await inventory.close();
    await fixture.sql([
      'ALTER TABLE access_state DROP COLUMN decay_boot_id',
      'ALTER TABLE access_state DROP COLUMN cooldown_boot_id',
    ]);
    final refused = await BackgroundWalletDescriptors.open(
      file: fixture.file,
      admission: fixture.admission,
    );
    expect((refused as Err).failure, isA<DatabaseNotReady>());
    final reopened = await open();
    expect(ok(await reopened.unlock('582039')).accepted, isTrue);
    await reopened.close();
    final background = await BackgroundWalletDescriptors.open(
      file: fixture.file,
      admission: fixture.admission,
    );
    expect(background, isA<Ok>());
    await (background as Ok<BackgroundWalletDescriptors, Failure>).value
        .close();
  });

  Future<List<Map<String, Object?>>> select(String query) async {
    final opened = await InventoryStore.open(
      fixture.file,
      fixture.admission,
      existing: true,
    );
    final store = (opened as Ok<InventoryStore, Failure>).value;
    try {
      return [
        for (final row in await store.database.customSelect(query).get())
          row.data,
      ];
    } finally {
      await store.close();
    }
  }

  Future<List<Map<String, Object?>>> walletMembers() => select(
    'SELECT view_id, wallet_id, label, birthday, is_default '
    'FROM wallet_members ORDER BY view_id, wallet_id',
  );

  String wallet(
    String id,
    String? secret, {
    String? label,
    int isDefault = 0,
  }) =>
      'INSERT INTO wallets (id, secret_fingerprint, master_fingerprint, '
      'signer, network, xpub, external_descriptor, internal_descriptor, '
      'label, birthday, is_default) VALUES '
      "('$id', ${secret == null ? 'NULL' : "'$secret'"}, "
      "'${secret ?? 'cccccccc'}', '${secret == null ? 'remote' : 'local'}', "
      "'bitcoinTestnet', 'xpub', 'external-$id', 'internal-$id', "
      "${label == null ? 'NULL' : "'$label'"}, '2026-11-21T00:00:00Z', "
      '$isDefault)';

  /// Two views as a development build left them, before wallet memberships:
  /// `all` holds seed aaaaaaaa and the watch-only wallet by id, `b` holds
  /// both seeds.
  Future<void> writeEarlyMemberships() async {
    await (await open()).close();
    await fixture.sql([
      "INSERT INTO views (id, name, background_enabled) VALUES ('b', 'B', 1)",
      wallet('seeded', 'aaaaaaaa', label: 'Seeded', isDefault: 1),
      wallet('sibling', 'aaaaaaaa'),
      wallet('other', 'bbbbbbbb', label: 'Other'),
      wallet('watch', null, label: 'Watch'),
      wallet('unlisted', null, label: 'Nobody'),
      "INSERT INTO view_members (view_id, member) VALUES "
          "('all', 'secret:aaaaaaaa'), ('all', 'wallet:watch'), "
          "('b', 'secret:aaaaaaaa'), ('b', 'secret:bbbbbbbb')",
      'DROP TABLE wallet_members',
      'DROP TABLE deletion_intents',
    ]);
  }

  Map<String, Object?> member(
    String view,
    String id, {
    String? label,
    int isDefault = 0,
  }) => {
    'view_id': view,
    'wallet_id': id,
    'label': label,
    'birthday': '2026-11-21T00:00:00Z',
    'is_default': isDefault,
  };

  test('a v1 file without wallet memberships lists in each view what its '
      'memberships showed, with the properties the wallet carried', () async {
    await writeEarlyMemberships();
    final refused = await BackgroundWalletDescriptors.open(
      file: fixture.file,
      admission: fixture.admission,
    );
    expect((refused as Err).failure, isA<DatabaseNotReady>());

    await adaptInForeground();
    expect(await walletMembers(), [
      member('all', 'seeded', label: 'Seeded', isDefault: 1),
      member('all', 'sibling'),
      member('all', 'watch', label: 'Watch'),
      member('b', 'other', label: 'Other'),
      member('b', 'seeded', label: 'Seeded', isDefault: 1),
      member('b', 'sibling'),
    ]);
    expect(
      await select('SELECT * FROM deletion_intents'),
      isEmpty,
      reason: 'the table exists and holds nothing yet',
    );
    expect(
      await select(
        "SELECT member FROM view_members WHERE member LIKE 'wallet:%'",
      ),
      isEmpty,
      reason: 'view members keep custody only',
    );
  });

  test('adapting again never overwrites a view property nor brings back a '
      'removed wallet', () async {
    await writeEarlyMemberships();
    await adaptInForeground();
    await fixture.sql([
      "UPDATE wallet_members SET label = 'Mine', is_default = 0 "
          "WHERE view_id = 'b' AND wallet_id = 'seeded'",
      "DELETE FROM wallet_members WHERE view_id = 'b' AND wallet_id = 'other'",
    ]);
    final adapted = await walletMembers();
    await adaptInForeground();
    expect(await walletMembers(), adapted);
    expect(adapted, contains(equals(member('b', 'seeded', label: 'Mine'))));
  });

  test('a file missing only the deletion intents gains them without '
      'touching memberships', () async {
    await writeEarlyMemberships();
    await adaptInForeground();
    final adapted = await walletMembers();
    await fixture.sql(['DROP TABLE deletion_intents']);
    await adaptInForeground();
    expect(await walletMembers(), adapted);
    expect(await select('SELECT * FROM deletion_intents'), isEmpty);
  });

  test('a v1 file missing custody networks gains them and preserves them on reopen', () async {
    await (await open()).close();
    await fixture.sql(['DROP TABLE seed_custody_networks']);

    final refused = await BackgroundWalletDescriptors.open(
      file: fixture.file,
      admission: fixture.admission,
    );
    expect((refused as Err).failure, isA<DatabaseNotReady>());
    await adaptInForeground();
    expect(await select('SELECT * FROM seed_custody_networks'), isEmpty);

    await fixture.sql([
      "INSERT INTO seed_custody_networks (fingerprint, network) "
          "VALUES ('aaaaaaaa', 'bitcoinMainnet')",
    ]);
    await adaptInForeground();
    expect(await select('SELECT * FROM seed_custody_networks'), [
      {'fingerprint': 'aaaaaaaa', 'network': 'bitcoinMainnet'},
    ]);
  });

  test('two foreground adaptations at once project the memberships '
      'once', () async {
    await writeEarlyMemberships();
    final both = await Future.wait([
      for (var i = 0; i < 2; i++)
        InventoryStore.open(
          fixture.file,
          fixture.admission,
          existing: true,
          adaptEarlyV1: true,
        ),
    ]);
    for (final result in both) {
      expect(result, isA<Ok>());
      await (result as Ok<InventoryStore, Failure>).value.close();
    }
    expect(await walletMembers(), hasLength(6));
  });
}
