import 'package:flutter_test/flutter_test.dart';
import 'package:secrets/src/crypto/access_verifier.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

/// Changing the PIN of a one-view installation is a proposal like any other:
/// it costs one attempt, which only time gives back.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;
  late SecretsInventory inventory;

  setUp(() async {
    fixture = await ViewFixture.create();
    inventory = ok(
      await SecretsInventory.open(
        file: fixture.file,
        admission: fixture.admission,
        authority: SessionAuthority(),
      ),
    );
    ok(await inventory.setCredential('123456'));
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  Future<int> failedAttempts() async =>
      ok(await inventory.accessStatus()).failedAttempts;

  test('the first PIN costs nothing', () async {
    expect(await failedAttempts(), 0);
  });

  test(
    'a change costs one attempt, which an unlock does not give back',
    () async {
      ok(await inventory.setCredential('654321'));
      expect(await failedAttempts(), 1);
      expect(await fixture.credentialRows(), 1);
      await inventory.lock();
      expect(ok(await inventory.unlock('123456')).accepted, isFalse);
      expect(ok(await inventory.unlock('654321')).accepted, isTrue);
      expect(await failedAttempts(), 2);
    },
  );

  test('proposing the PIN in force still costs one attempt', () async {
    ok(await inventory.setCredential('123456'));
    expect(await failedAttempts(), 1);
    expect(await fixture.credentialRows(), 1);
  });

  test('a single view never starts Mirage', () async {
    ok(await inventory.setCredential('654321'));
    expect(await fixture.mirageActive(), isFalse);
  });

  test('a proposal derives as much whether or not it matches', () async {
    Future<int> cost(String pin) async {
      final before = AccessVerifier.derivations;
      ok(await inventory.setCredential(pin));
      return AccessVerifier.derivations - before;
    }

    final matching = await cost('123456');
    final unmatched = await cost('777777');
    expect(unmatched, matching);
  });

  test('an unlock derives as much as with three PINs', () async {
    await inventory.lock();
    final before = AccessVerifier.derivations;
    ok(await inventory.unlock('000000'));
    ok(await inventory.unlock('123456'));
    expect(AccessVerifier.derivations - before, 6);
  });
}
