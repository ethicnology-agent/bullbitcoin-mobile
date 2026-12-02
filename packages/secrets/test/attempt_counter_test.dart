import 'package:flutter_test/flutter_test.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

/// A successful unlock never forgives failed attempts, so the counter tells
/// nothing about how many PINs exist.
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
    await inventory.lock();
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  test('three misses, an unlock and a miss leave four failures and a '
      'minute to wait, with one credential', () async {
    final sequence = await missesUnlockMiss(inventory, pin: '123456');
    expect(sequence, expectedSequence);
  });
}

/// What a holder of [pin] observes over three misses, an unlock with [pin]
/// and one more miss.
Future<List<(bool, int, int)>> missesUnlockMiss(
  SecretsInventory inventory, {
  required String pin,
}) async {
  final seen = <(bool, int, int)>[];
  Future<void> enter(String candidate) async {
    final attempt = ok(await inventory.authenticate(candidate)).attempt;
    seen.add((
      attempt.accepted,
      attempt.failedAttempts,
      // Whole minutes of the wait, for a stable comparison.
      (attempt.remaining.inSeconds + 30) ~/ 60,
    ));
  }

  for (var i = 0; i < 3; i++) {
    await enter('000000');
  }
  await enter(pin);
  await inventory.lock();
  await enter('000000');
  return seen;
}

const expectedSequence = [
  (false, 1, 0),
  (false, 2, 0),
  (false, 3, 0),
  (true, 3, 0),
  (false, 4, 1),
];
