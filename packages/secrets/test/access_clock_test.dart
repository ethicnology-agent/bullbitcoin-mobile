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
    ok(await inventory.setCredential('417263'));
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
      'UPDATE access_state SET failed_attempts = $attempts, '
          'locked_until = $years WHERE singleton = 1',
    ]);
  }

  test('a far deadline is bounded by the cooldown of its attempts', () async {
    await lockFromTheFuture(attempts: 4);
    inventory = await open();
    final status = ok(await inventory.accessStatus());
    expect(status.remaining, lessThanOrEqualTo(const Duration(seconds: 60)));
    expect(status.remaining, greaterThan(Duration.zero));
  });

  test('the fourth failure waits one minute', () async {
    await fixture.sql([
      'UPDATE access_state SET failed_attempts = 3 WHERE singleton = 1',
    ]);
    inventory = await open();
    final refused = ok(await inventory.authenticate('9999'));
    expect(refused.attempt.accepted, isFalse);
    expect(refused.attempt.remaining, greaterThan(const Duration(seconds: 59)));
    expect(
      refused.attempt.remaining,
      lessThanOrEqualTo(const Duration(seconds: 60)),
    );
  });

  test('each failure after the third adds one minute', () async {
    await fixture.sql([
      'UPDATE access_state SET failed_attempts = 6 WHERE singleton = 1',
    ]);
    inventory = await open();
    final status = ok(await inventory.accessStatus());
    expect(status.remaining, greaterThan(const Duration(seconds: 179)));
    expect(status.remaining, lessThanOrEqualTo(const Duration(minutes: 3)));
  });

  test('the cooldown never exceeds one hour', () async {
    await lockFromTheFuture(attempts: 1000);
    inventory = await open();
    final status = ok(await inventory.accessStatus());
    expect(status.remaining, greaterThan(const Duration(minutes: 59)));
    expect(status.remaining, lessThanOrEqualTo(const Duration(hours: 1)));
    final refused = ok(await inventory.authenticate('417263'));
    expect(refused.attempt.accepted, isFalse);
    final until = ok(await inventory.accessStatus()).lockedUntil;
    expect(
      until?.isBefore(DateTime.now().add(const Duration(minutes: 61))),
      isTrue,
      reason: 'the bounded deadline is written back within one hour',
    );
  });

  test('a deadline recorded without its wait runs the full wait from the '
      'first unlock attempt', () async {
    final soon = DateTime.now()
        .add(const Duration(seconds: 20))
        .millisecondsSinceEpoch;
    await fixture.sql([
      'UPDATE access_state SET failed_attempts = 4, '
          'locked_until = $soon WHERE singleton = 1',
    ]);
    inventory = await open();
    final refused = ok(await inventory.authenticate('417263'));
    expect(refused.attempt.accepted, isFalse);
    final status = ok(await inventory.accessStatus());
    expect(status.remaining, greaterThan(const Duration(seconds: 50)));
    expect(
      status.lockedUntil?.isAfter(
        DateTime.now().add(const Duration(seconds: 50)),
      ),
      isTrue,
    );
  });

  test(
    'a far deadline with no cooldown earned does not block the PIN',
    () async {
      await lockFromTheFuture(attempts: 3);
      inventory = await open();
      final result = ok(await inventory.authenticate('417263'));
      expect(result.attempt.accepted, isTrue);
    },
  );

  test('the bounded deadline is written back within the cooldown', () async {
    await lockFromTheFuture(attempts: 4);
    inventory = await open();
    final refused = ok(await inventory.authenticate('417263'));
    expect(refused.attempt.accepted, isFalse);
    final until = ok(await inventory.accessStatus()).lockedUntil;
    expect(until, isNotNull);
    expect(
      until?.isBefore(DateTime.now().add(const Duration(seconds: 61))),
      isTrue,
    );
  });

  test('a clock moved forward past the deadline and a restart do not '
      'shorten the cooldown', () async {
    // Five failures earn two minutes; the clock then jumps a day ahead, so
    // the persisted deadline lies in the past when the app starts again.
    final passed = DateTime.now()
        .subtract(const Duration(seconds: 1))
        .millisecondsSinceEpoch;
    await fixture.sql([
      'UPDATE access_state SET failed_attempts = 5, '
          'locked_until = $passed WHERE singleton = 1',
    ]);
    inventory = await open();
    final status = ok(await inventory.accessStatus());
    expect(status.remaining, greaterThan(const Duration(seconds: 119)));
    final refused = ok(await inventory.authenticate('417263'));
    expect(refused.attempt.accepted, isFalse);
  });
}
