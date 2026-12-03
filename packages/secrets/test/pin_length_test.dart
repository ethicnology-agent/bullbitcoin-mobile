import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart'
    show PinTooLongFailure, PinTooShortFailure;
import 'package:secrets/src/crypto/access_verifier.dart';
import 'package:secrets/src/data/inventory_store.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

/// A PIN set or changed from now on has at least six digits. A PIN set before
/// keeps opening the inventory.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;
  late SessionAuthority authority;
  late SecretsInventory inventory;

  Future<SecretsInventory> open() async => ok(
    await SecretsInventory.open(
      file: fixture.file,
      admission: fixture.admission,
      authority: authority,
    ),
  );

  setUp(() async {
    fixture = await ViewFixture.create();
    authority = SessionAuthority();
    inventory = await open();
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  Failure failureOf(Result<void, Failure> result) => switch (result) {
    Err(:final failure) => failure,
    Ok() => fail('expected a refusal'),
  };

  test('a first PIN shorter than six digits is refused and nothing is '
      'protected', () async {
    for (final pin in ['1234', '12345', '', '12345a', '١٢٣٤٥٦']) {
      expect(
        failureOf(await inventory.setCredential(pin)),
        isA<PinTooShortFailure>(),
        reason: '"$pin" is not six digits',
      );
    }
    expect(ok(await inventory.isProtected()), isFalse);
  });

  test('six to eight digits are accepted', () async {
    ok(await inventory.setCredential('582039'));
    ok(await inventory.setCredential('58203917'));
    await inventory.lock();
    expect(ok(await inventory.unlock('58203917')).accepted, isTrue);
  });

  test(
    'a change to a shorter PIN is refused and the PIN in force stays',
    () async {
      ok(await inventory.setCredential('582039'));
      expect(
        failureOf(await inventory.setCredential('1234')),
        isA<PinTooShortFailure>(),
      );
      await inventory.lock();
      expect(ok(await inventory.unlock('1234')).accepted, isFalse);
      expect(ok(await inventory.unlock('582039')).accepted, isTrue);
    },
  );

  test('a PIN set before the rule keeps opening the inventory', () async {
    ok(await inventory.setCredential('582039'));
    await inventory.close();
    // The verifier of a four-digit PIN, as an earlier release stored it.
    final opened = await InventoryStore.open(
      fixture.file,
      fixture.admission,
      existing: true,
    );
    final store = (opened as Ok<InventoryStore, Failure>).value;
    try {
      final salt = AccessVerifier.newSalt();
      final verifier = await AccessVerifier.derive('1234', salt);
      await store.database.customStatement(
        'UPDATE credentials SET salt = ?, verifier = ?',
        [salt, verifier],
      );
    } finally {
      await store.close();
    }
    inventory = await open();
    expect(ok(await inventory.unlock('1234')).accepted, isTrue);
  });

  test('more than eight digits, which the unlock screen cannot take, are '
      'refused', () async {
    expect(PinLength.maximum, 8);
    expect(
      failureOf(await inventory.setCredential('123456789')),
      isA<PinTooLongFailure>(),
    );
    expect(ok(await inventory.isProtected()), isFalse);
  });
}
