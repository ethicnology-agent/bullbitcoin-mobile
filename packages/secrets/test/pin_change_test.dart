import 'package:flutter_test/flutter_test.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

/// Changing the PIN of a one-view installation is a proposal like any other:
/// it costs one attempt, which only an unlock gives back.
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

  test('a change costs one attempt and an unlock with the new PIN gives it '
      'back', () async {
    ok(await inventory.setCredential('654321'));
    expect(await failedAttempts(), 1);
    expect(await fixture.credentialRows(), 1);
    await inventory.lock();
    expect(ok(await inventory.unlock('123456')).accepted, isFalse);
    expect(ok(await inventory.unlock('654321')).accepted, isTrue);
    expect(await failedAttempts(), 0);
  });

  test('proposing the PIN in force still costs one attempt', () async {
    ok(await inventory.setCredential('123456'));
    expect(await failedAttempts(), 1);
    expect(await fixture.credentialRows(), 1);
  });

  test('a single view never starts Mirage', () async {
    ok(await inventory.setCredential('654321'));
    expect(await fixture.mirageActive(), isFalse);
  });

  test('a single view can still remove its PIN', () async {
    ok(await inventory.removeCredential());
    expect(ok(await inventory.isProtected()), isFalse);
    expect(await fixture.credentialRows(), 0);
  });
}
