import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart' show SecretFailure, SecretNotFoundFailure;
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

void main() => multiViewSuite(_suite);

void _suite() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;
  late SessionAuthority authority;
  late SecretsInventory inventory;
  final owned = viewWallet('owned', signer: 'local', fingerprint: 'aaaaaaaa');

  setUp(() async {
    fixture = await ViewFixture.create();
    authority = SessionAuthority();
    inventory = ok(
      await SecretsInventory.open(
        file: fixture.file,
        admission: fixture.admission,
        authority: authority,
      ),
    );
    authority.grant('all');
    ok(await inventory.registerProvedWalletForTesting(owned));
    await fixture.sqlWhileOpen(inventory, [
      "INSERT INTO views (id, name, background_enabled) VALUES ('b', 'B', 1)",
    ]);
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  test('a view cannot claim the secret another view holds by naming its '
      'fingerprint', () async {
    authority.grant('b');
    // A second wallet that only repeats the public fingerprint of view A's
    // seed: it must not make that seed a member of view B.
    final claim = viewWallet(
      'claim',
      signer: 'local',
      fingerprint: 'aaaaaaaa',
      network: 'bitcoinRegtest',
    );
    final result = await inventory.registerWallet(
      claim,
      session: present(inventory.foregroundSession.capture()),
    );
    expect(
      (result as Err<void, SecretFailure>).failure,
      isA<SecretNotFoundFailure>(),
    );
    expect(ok(await inventory.listWallets()), isEmpty);
    expect(ok(await inventory.referencedFingerprints()), isEmpty);
    expect(ok(await inventory.findWallet(owned.id)), isNull);

    authority.grant('all');
    expect(ok(await inventory.listWallets()).map((w) => w.id), [owned.id]);
  });

  test('a secret still registers in the view that holds it', () async {
    final sibling = viewWallet(
      'sibling',
      signer: 'local',
      fingerprint: 'aaaaaaaa',
      network: 'bitcoinMainnet',
    );
    ok(
      await inventory.registerWallet(
        sibling,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    expect(ok(await inventory.listWallets()), hasLength(2));
  });

  test('a secret nobody holds is refused alike without the words', () async {
    authority.grant('b');
    final result = await inventory.registerWallet(
      viewWallet('fresh', signer: 'local', fingerprint: 'bbbbbbbb'),
      session: present(inventory.foregroundSession.capture()),
    );
    expect(
      (result as Err<void, SecretFailure>).failure,
      isA<SecretNotFoundFailure>(),
      reason: 'the same outcome as for a seed another view holds',
    );
    expect(ok(await inventory.referencedFingerprints()), isEmpty);
  });
}
