import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart' show BackupRequiredFailure;
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

void main() => multiViewSuite(_suite);

/// Protection is all or none: no PIN anywhere, or a PIN on every view.
void _suite() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;
  late SessionAuthority authority;
  late ViewProofs proofs;
  late SecretsInventory inventory;

  Future<SecretsInventory> open() async => ok(
    await SecretsInventory.open(
      file: fixture.file,
      admission: fixture.admission,
      backupVerification: proofs,
      authority: authority,
    ),
  );

  setUp(() async {
    fixture = await ViewFixture.create();
    await fixture.sql([
      "INSERT INTO views (id, name, background_enabled) VALUES ('b', 'Bravo', 1)",
      "INSERT INTO views (id, name, background_enabled) VALUES ('c', 'Charlie', 1)",
    ]);
    authority = SessionAuthority();
    proofs = ViewProofs();
    inventory = await open();
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  List<String> names(OpenedViews views) => [
    for (final view in views.views) view.name,
  ];

  group('the first PIN', () {
    test('protects every view at once', () async {
      ok(await inventory.setCredential('123456'));
      expect(
        present(inventory.openedViews).views.every((v) => v.isProtected),
        isTrue,
      );
      await inventory.lock();
      expect(ok(await inventory.authenticate('000000')).views, isNull);
      final opened = ok(await inventory.authenticate('123456'));
      expect(names(present(opened.views)), ['All', 'Bravo', 'Charlie']);
      expect(await fixture.credentialRows(), 1);
    });

    test('proves the seeds of every view, and a missing proof protects '
        'nothing', () async {
      await inventory.insertWalletInViewForTesting(
        view: 'c',
        wallet: viewWallet('cold', fingerprint: 'fedcba98', signer: 'local'),
      );
      proofs.missing.add('fedcba98');
      expect(ok(await inventory.unbackedSecrets()).map((f) => f.hex), [
        'fedcba98',
      ]);
      final refused = await inventory.setCredential('123456');
      expect(
        (refused as Err<void, Failure>).failure,
        isA<BackupRequiredFailure>(),
      );
      expect(ok(await inventory.isProtected()), isFalse);
      expect(await fixture.credentialRows(), 0);
      expect(await fixture.mirageActive(), isFalse);
    });

    test('over two views or more starts Mirage, which stays on', () async {
      expect(await fixture.mirageActive(), isFalse);
      ok(await inventory.setCredential('123456'));
      expect(await fixture.mirageActive(), isTrue);
      ok(await inventory.setCredential('654321'));
      expect(await fixture.mirageActive(), isTrue);
    });
  });
}
