import 'package:flutter_test/flutter_test.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

/// A lock deadline written while the device clock ran ahead must not outlive
/// the cooldown the attempt count earns once the clock is restored.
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
    authority.grant('all');
    ok(await inventory.setCredential('1111'));
    await inventory.lock();
    await inventory.close();
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  Future<void> lockFromTheFuture({required int attempts}) {
    final years = DateTime.now()
        .add(const Duration(days: 3650))
        .millisecondsSinceEpoch;
    return fixture.sql([
      'UPDATE credentials SET failed_attempts = $attempts, '
          'locked_until = $years',
    ]);
  }

  test('a far deadline is bounded by the cooldown of its attempts', () async {
    await lockFromTheFuture(attempts: 4);
    inventory = await open();
    final status = ok(await inventory.accessStatus());
    expect(status.remaining, lessThanOrEqualTo(const Duration(seconds: 30)));
    expect(status.remaining, greaterThan(Duration.zero));
    final shown = status.lockedUntil;
    expect(shown, isNotNull);
    expect(
      shown?.isBefore(DateTime.now().add(const Duration(seconds: 31))),
      isTrue,
      reason: 'the deadline shown is the bounded one',
    );
  });

  test('a deadline within the earned cooldown is left as written', () async {
    final soon = DateTime.now()
        .add(const Duration(seconds: 20))
        .millisecondsSinceEpoch;
    await fixture.sql([
      'UPDATE credentials SET failed_attempts = 4, '
          'locked_until = $soon',
    ]);
    inventory = await open();
    final refused = ok(await inventory.authenticate('1111'));
    expect(refused.attempt.accepted, isFalse);
    final until = ok(await inventory.accessStatus()).lockedUntil;
    expect(until?.millisecondsSinceEpoch, soon);
  });

  test(
    'a far deadline with no cooldown earned does not block the PIN',
    () async {
      await lockFromTheFuture(attempts: 3);
      inventory = await open();
      final result = ok(await inventory.authenticate('1111'));
      expect(result.attempt.accepted, isTrue);
    },
  );

  test('the bounded deadline is written back within the cooldown', () async {
    await lockFromTheFuture(attempts: 4);
    inventory = await open();
    final refused = ok(await inventory.authenticate('1111'));
    expect(refused.attempt.accepted, isFalse);
    final until = ok(await inventory.accessStatus()).lockedUntil;
    expect(until, isNotNull);
    expect(
      until?.isBefore(DateTime.now().add(const Duration(seconds: 31))),
      isTrue,
    );
  });
}
