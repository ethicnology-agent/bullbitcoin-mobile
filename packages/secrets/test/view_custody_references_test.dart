import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/custody.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

void main() => multiViewSuite(_suite);

/// A seed another view holds is referenced, with or without a wallet of it.
void _suite() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;
  late SessionAuthority authority;
  late SecretsInventory inventory;
  late Secrets secrets;
  late OpenedViews opened;
  late SeedReferences references;
  late Fingerprint seed;
  late RegisteredWallet mine;

  setUp(() async {
    fixture = await ViewFixture.create();
    authority = SessionAuthority();
    final proofs = ViewProofs();
    inventory = ok(
      await SecretsInventory.open(
        file: fixture.file,
        admission: fixture.admission,
        backupVerification: proofs,
        authority: authority,
      ),
    );
    secrets = Secrets(
      scratchDirectory: () async => fixture.directory.path,
      authority: authority,
    );
    references = SeedReferences.forInventory(
      inventory,
      admission: SqliteParentCustodyAdmission(
        directory: () async => fixture.directory.path,
        mayCreate: true,
      ),
      backupVerification: proofs,
    );
    await inventory.lock();
    opened = present(ok(await inventory.authenticate('')).views);
    seed = ok(await secrets.generate()).id;
    mine = viewWallet('mine', signer: 'local', fingerprint: seed.hex);
    ok(await inventory.registerWallet(mine));
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  test('removing the last wallet of a seed another view holds leaves the '
      'seed referenced and its words stored', () async {
    final work = ok(
      await opened.administration.create(name: 'Work', secrets: {seed}),
    );
    ok(await opened.activate(work.id));
    ok(await inventory.removeWallet(mine.id));
    ok(await opened.activate(const ViewId('all')));
    ok(await inventory.removeWallet(mine.id));

    final deleted = await references.deleteUnreferenced(secrets, seed);
    expect(
      (deleted as Err).failure,
      isA<ParentCustodyReferencedFailure>(),
      reason: 'the view Work still holds the seed',
    );
    ok(await opened.activate(work.id));
    expect(ok(await secrets.fetch(seed)).id, seed);
  });

  test('a seed only the view in use held is still deleted with its last '
      'wallet', () async {
    ok(await inventory.removeWallet(mine.id));
    ok(await references.deleteUnreferenced(secrets, seed));
    expect(
      (await secrets.fetch(seed) as Err).failure,
      isA<SecretNotFoundFailure>(),
    );
  });
}
