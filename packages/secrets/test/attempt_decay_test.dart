import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/src/data/inventory_store.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

/// The time since boot the test decides.
final class _BootClock implements BootClock {
  Duration? reading = const Duration(hours: 10);

  @override
  Duration? now() => reading;

  String? boot = 'boot-a';

  @override
  String? bootId() => boot;

  /// The time this process measured; it starts again with every process,
  /// which the tests reopening the inventory stand for.
  Duration process = Duration.zero;

  @override
  Duration processElapsed() => process;

  void advance(Duration by) {
    reading = (reading ?? Duration.zero) + by;
    process += by;
  }
}

/// One failed attempt is forgotten per full hour of boot-clock time, sleep
/// included; the wall clock never speeds it up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;
  late _BootClock clock;
  late SecretsInventory inventory;

  Future<SecretsInventory> open() async => ok(
    await SecretsInventory.open(
      file: fixture.file,
      admission: fixture.admission,
      authority: SessionAuthority(),
      bootClock: clock,
    ),
  );

  setUp(() async {
    fixture = await ViewFixture.create();
    clock = _BootClock();
    inventory = await open();
    ok(await inventory.setCredential('582039'));
    await inventory.lock();
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  Future<int> failures() async =>
      ok(await inventory.accessStatus()).failedAttempts;

  Future<void> miss(int times) async {
    for (var i = 0; i < times; i++) {
      ok(await inventory.authenticate('000000'));
    }
  }

  test(
    'a failure is forgotten per full hour, and a partial hour is kept',
    () async {
      await miss(3);
      expect(await failures(), 3);
      clock.advance(const Duration(minutes: 59));
      expect(await failures(), 3);
      clock.advance(const Duration(minutes: 2));
      expect(await failures(), 2);
      clock.advance(const Duration(minutes: 59));
      expect(await failures(), 1, reason: 'the minute left over counts');
      clock.advance(const Duration(hours: 5));
      expect(await failures(), 0);
    },
  );

  test('decay is kept across a restart', () async {
    await miss(3);
    await inventory.close();
    clock.advance(const Duration(hours: 2));
    inventory = await open();
    expect(await failures(), 1);
  });

  test('a wall-clock jump forgets nothing', () async {
    await miss(3);
    final years = DateTime.now()
        .add(const Duration(days: 3650))
        .millisecondsSinceEpoch;
    await fixture.sql([
      'UPDATE access_state SET locked_until = $years WHERE singleton = 1',
    ]);
    expect(await failures(), 3);
  });

  test('after a reboot only the time since boot counts', () async {
    await miss(3);
    // Rebooted: the clock restarts below the saved reading.
    clock.reading = const Duration(minutes: 30);
    expect(await failures(), 3);
    clock.reading = const Duration(hours: 1, minutes: 10);
    expect(await failures(), 2);
    clock.advance(const Duration(minutes: 55));
    expect(await failures(), 1, reason: 'decay goes on from the boot origin');
  });

  test('time spent with no failure is not credited to later ones', () async {
    clock.advance(const Duration(hours: 24));
    expect(await failures(), 0);
    await miss(2);
    clock.advance(const Duration(minutes: 30));
    expect(await failures(), 2);
  });

  test('an unreadable clock forgets nothing', () async {
    await miss(2);
    clock.reading = null;
    expect(await failures(), 2);
  });

  test('a proposal sees the decayed count', () async {
    ok(await inventory.unlock('582039'));
    await miss(4);
    expect(await failures(), 4);
    clock.advance(const Duration(hours: 3));
    // One failure left and no cooldown: a proposal is admitted and spends one.
    ok(await inventory.setCredential('371958'));
    expect(await failures(), 2);
  });

  test('reading the status writes nothing, so another writer cannot hold it '
      'up', () async {
    await miss(2);
    clock.advance(const Duration(hours: 1));
    final opened = await InventoryStore.open(
      fixture.file,
      fixture.admission,
      existing: true,
    );
    final writer = (opened as Ok<InventoryStore, Failure>).value;
    try {
      await writer.database.customStatement('BEGIN IMMEDIATE');
      final clock = Stopwatch()..start();
      final status = await inventory.accessStatus();
      expect(clock.elapsed, lessThan(const Duration(seconds: 1)));
      expect(ok(status).failedAttempts, 1, reason: 'decay is shown');
      await writer.database.customStatement('ROLLBACK');
    } finally {
      await writer.close();
    }
  });

  test('after a reboot past the earlier uptime, the whole time since boot '
      'counts', () async {
    clock.reading = const Duration(minutes: 30);
    await miss(3);
    clock
      ..boot = 'boot-b'
      ..reading = const Duration(hours: 2);
    expect(await failures(), 1);
  });
}
