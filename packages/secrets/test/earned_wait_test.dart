import 'package:flutter_test/flutter_test.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

final class _BootClock implements BootClock {
  Duration? reading = const Duration(hours: 10);

  /// Pauses of the process just before the next boot-clock reads, in order:
  /// both clocks move on by each before its reading is taken.
  final List<Duration> pausesBeforeReads = [];

  @override
  Duration? now() {
    if (pausesBeforeReads.isNotEmpty) {
      final pause = pausesBeforeReads.removeAt(0);
      process += pause;
      final current = reading;
      if (current != null) reading = current + pause;
    }
    return reading;
  }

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

/// A failure earns a wait that runs on the boot clock: it is owed once, in
/// full, across restarts and wall-clock changes, and never again once it has
/// elapsed or an unlock has followed it.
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

  Future<void> relaunch() async {
    await inventory.close();
    inventory = await open();
  }

  setUp(() async {
    fixture = await ViewFixture.create();
    clock = _BootClock();
    inventory = await open();
    ok(await inventory.setCredential('123456'));
    await inventory.lock();
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  Future<AccessAttempt> status() async => ok(await inventory.accessStatus());

  Future<void> miss(int times) async {
    for (var i = 0; i < times; i++) {
      ok(await inventory.authenticate('000000'));
    }
  }

  /// Four misses, then a fifth once the first wait is over: five failures
  /// and two minutes earned.
  Future<void> fiveFailures() async {
    await miss(4);
    clock.advance(const Duration(seconds: 61));
    await miss(1);
    final earned = await status();
    expect(earned.failedAttempts, 5);
    expect(earned.remaining, const Duration(minutes: 2));
  }

  test('a wait that elapsed does not come back on relaunch', () async {
    await fiveFailures();
    clock.advance(const Duration(seconds: 121));
    expect((await status()).remaining, Duration.zero);
    await relaunch();
    final after = await status();
    expect(after.remaining, Duration.zero);
    expect(after.lockedUntil, isNull);
    expect(after.failedAttempts, 5, reason: 'no new failure');
    expect(ok(await inventory.unlock('123456')).accepted, isTrue);
  });

  test('an unlock after the wait leaves none on relaunch', () async {
    await miss(4);
    clock.advance(const Duration(seconds: 61));
    expect(ok(await inventory.unlock('123456')).accepted, isTrue);
    await relaunch();
    expect((await status()).remaining, Duration.zero);
  });

  test('a forward wall-clock jump and a relaunch still wait the full earned '
      'time', () async {
    await fiveFailures();
    final past = DateTime.now()
        .subtract(const Duration(days: 1))
        .millisecondsSinceEpoch;
    await fixture.sql([
      'UPDATE access_state SET locked_until = $past WHERE singleton = 1',
    ]);
    clock.advance(const Duration(seconds: 20));
    await relaunch();
    expect((await status()).remaining, const Duration(seconds: 100));
    expect(ok(await inventory.unlock('123456')).accepted, isFalse);
  });

  group('forgetting a failure during a wait', () {
    // One minute earned by a fourth failure, the hour that forgets one
    // failure ending ten seconds later.
    setUp(() async {
      await fixture.sql([
        'UPDATE access_state SET failed_attempts = 3, '
            'decay_boot_ms = ${(clock.reading ?? Duration.zero).inMilliseconds - 3590000} '
            'WHERE singleton = 1',
      ]);
      await relaunch();
      await miss(1);
      expect((await status()).remaining, const Duration(minutes: 1));
      clock.advance(const Duration(seconds: 10));
    });

    test('never shortens the earned wait', () async {
      final live = await status();
      expect(live.failedAttempts, 3);
      expect(live.remaining, const Duration(seconds: 50));
      expect(live.lockedUntil, isNotNull);
      expect(ok(await inventory.unlock('123456')).accepted, isFalse);
    });

    test('never shortens it after a relaunch either', () async {
      await relaunch();
      expect((await status()).remaining, const Duration(seconds: 50));
    });

    test('never brings it back once it has elapsed', () async {
      clock.advance(const Duration(minutes: 1));
      expect((await status()).remaining, Duration.zero);
      clock.advance(const Duration(hours: 1));
      await relaunch();
      final after = await status();
      expect(after.remaining, Duration.zero);
      expect(after.lockedUntil, isNull);
    });
  });

  test('without a boot clock, a wall clock set back neither prolongs nor '
      're-arms the wait', () async {
    clock.reading = null;
    // Four failures recorded before the earned wait was stored, and a wall
    // clock since set back a day, so the deadline looks a day away.
    final ahead = DateTime.now()
        .add(const Duration(days: 1))
        .millisecondsSinceEpoch;
    await fixture.sql([
      'UPDATE access_state SET failed_attempts = 4, locked_until = $ahead, '
          'cooldown_ms = NULL, cooldown_boot_ms = NULL WHERE singleton = 1',
    ]);
    await relaunch();
    expect((await status()).remaining, const Duration(minutes: 1));
    clock.process += const Duration(milliseconds: 1500);
    expect(
      (await status()).remaining,
      lessThan(const Duration(seconds: 59)),
      reason: 'only the time this process measured counts',
    );
    ok(await inventory.authenticate('000000'));
    expect(
      (await status()).remaining,
      lessThanOrEqualTo(const Duration(minutes: 1)),
    );
  });

  test('a wait recorded without its duration is captured before failures '
      'are forgotten', () async {
    final boot = (clock.reading ?? Duration.zero).inMilliseconds;
    // Four failures, recorded before the earned wait was stored, whose decay
    // hour ended long ago: two of them are about to be forgotten.
    await fixture.sql([
      'UPDATE access_state SET failed_attempts = 4, locked_until = NULL, '
          'cooldown_ms = NULL, cooldown_boot_ms = NULL, '
          'decay_boot_ms = ${boot - 2 * 3600000} WHERE singleton = 1',
    ]);
    await relaunch();
    final shown = await status();
    expect(shown.failedAttempts, 2);
    expect(shown.remaining, const Duration(minutes: 1));
    expect(ok(await inventory.unlock('123456')).accepted, isFalse);
    expect((await status()).remaining, const Duration(minutes: 1));
  });

  group('across a reboot', () {
    test(
      'only the time since boot counts, even past the earlier uptime',
      () async {
        clock.reading = const Duration(seconds: 30);
        await miss(4);
        expect((await status()).remaining, const Duration(minutes: 1));
        clock
          ..boot = 'boot-b'
          ..reading = const Duration(seconds: 29);
        await relaunch();
        expect((await status()).remaining, const Duration(seconds: 31));
        clock.reading = const Duration(seconds: 31);
        expect((await status()).remaining, const Duration(seconds: 29));
      },
    );

    test('a wait that elapsed before the reboot does not come back', () async {
      await miss(4);
      clock.advance(const Duration(seconds: 61));
      await relaunch();
      expect((await status()).remaining, Duration.zero);
      clock
        ..boot = 'boot-b'
        ..reading = const Duration(seconds: 5);
      await relaunch();
      expect((await status()).remaining, Duration.zero);
      expect(ok(await inventory.unlock('123456')).accepted, isTrue);
    });
  });

  test(
    'with an unreadable clock, reading the status records nothing: a '
    'wait served in a process that ends before any write is owed again',
    () async {
      clock.reading = null;
      await miss(4);
      expect((await status()).remaining, const Duration(minutes: 1));
      clock.advance(const Duration(seconds: 61));
      expect((await status()).remaining, Duration.zero);
      await inventory.lock();
      await relaunch();
      // The conservative residual: never shorter, never an extra guess.
      expect((await status()).remaining, const Duration(minutes: 1));
    },
  );

  test('with an unreadable clock, an unlock after the wait records it as '
      'served', () async {
    clock.reading = null;
    await miss(4);
    clock.advance(const Duration(seconds: 61));
    expect(ok(await inventory.unlock('123456')).accepted, isTrue);
    await relaunch();
    expect((await status()).remaining, Duration.zero);
  });

  test('a boot clock that fails for a moment resumes the wait where this '
      'process left it', () async {
    await miss(4);
    clock.advance(const Duration(seconds: 50));
    expect((await status()).remaining, const Duration(seconds: 10));
    clock.reading = null;
    expect((await status()).remaining, const Duration(seconds: 10));
    clock.process += const Duration(seconds: 4);
    expect((await status()).remaining, const Duration(seconds: 6));
  });

  test('with no boot name, a reboot past the earlier uptime never makes the '
      'wait grow', () async {
    clock
      ..boot = null
      ..reading = const Duration(seconds: 30);
    await miss(4);
    // Rebooted below the earlier uptime, then running past it.
    clock.reading = const Duration(seconds: 29);
    await relaunch();
    final first = (await status()).remaining;
    clock.advance(const Duration(seconds: 2));
    final second = (await status()).remaining;
    expect(second, lessThanOrEqualTo(first));
    expect(second, first - const Duration(seconds: 2));
    expect(first, lessThanOrEqualTo(const Duration(minutes: 1)));
  });

  test('a pause just before a boot-clock read is not credited twice when the '
      'next read fails', () async {
    await miss(4);
    // A status read reads the boot clock for the decay, then for the wait;
    // the process pauses just before the second.
    clock.pausesBeforeReads.addAll([
      Duration.zero,
      const Duration(seconds: 20),
    ]);
    expect((await status()).remaining, const Duration(seconds: 40));
    clock.reading = null;
    expect(
      (await status()).remaining,
      const Duration(seconds: 40),
      reason: 'the stopwatch resumes from the time of the reading',
    );
  });
}
