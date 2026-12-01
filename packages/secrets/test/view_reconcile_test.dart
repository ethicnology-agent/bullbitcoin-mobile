import 'package:flutter_test/flutter_test.dart';
import 'package:secrets/src/data/owner_keychain.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

void main() => multiViewSuite(_suite);

/// A legacy PIN reconciled into an inventory admitted by an older build.
void _suite() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;

  setUp(() async => fixture = await ViewFixture.create());
  tearDown(() async => fixture.close());

  test('a sibling view without a credential takes the reconciled one, and the '
      'replaced PIN owes nothing', () async {
    await fixture.sql([
      "UPDATE access_state SET import_receipt = 'split-v1/secrets'",
      'INSERT INTO credentials (id, scheme, salt, params, verifier) VALUES '
          "('credential-live', 'argon2id-v19', zeroblob(16), "
          "'m=65536,t=3,p=4', zeroblob(32)), "
          "('credential-other', 'argon2id-v19', zeroblob(16), "
          "'m=65536,t=3,p=4', zeroblob(32))",
      "UPDATE views SET credential_id = 'credential-live'",
      "INSERT INTO views (id, name, background_enabled, credential_id) "
          "VALUES ('o', 'Other', 1, 'credential-other'), "
          "('b', 'Bravo', 1, NULL)",
      'INSERT INTO credential_skips (credential_id, skipped_id) '
          "VALUES ('credential-live', 'credential-other')",
    ]);
    ok(await OwnerKeychain().write(OwnerKey.pin, '4321'));
    final inventory = ok(
      await SecretsInventory.open(
        file: fixture.file,
        admission: fixture.admission,
        authority: SessionAuthority(),
      ),
    );
    try {
      final credentials = await fixture.credentials();
      expect(credentials['b']?.id, 'credential-live');
      expect(credentials['all']?.id, 'credential-live');
      expect(await fixture.skips(), isEmpty);
      final opened = present(ok(await inventory.authenticate('4321')).views);
      expect(opened.views.map((v) => v.name), ['All', 'Bravo']);
    } finally {
      await inventory.close();
    }
  });
}
