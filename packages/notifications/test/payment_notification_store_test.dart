import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:bull_logger/bull_logger.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifications/notifications.dart';
import 'package:notifications/payment_store.dart';
import 'package:notifications/setup.dart';
import 'package:notifications/testing.dart';
import 'package:primitives/primitives.dart';

void main() {
  late Directory directory;
  late String path;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('payment_store_');
    log = Logger.replace(directory: directory);
    path = '${directory.path}/$paymentNotificationOutboxFilename';
  });

  tearDown(() async {
    await log.flush();
    directory.deleteSync(recursive: true);
  });

  /// One pending aggregate, recorded as a background sync would.
  Future<void> pending() async {
    final store = (openForegroundNotificationStore(
      path,
    ) as Ok<NotificationStoreRepository, NotificationsFailure>).value;
    final owner = WalletNotificationOwner('alice');
    expect(await store.recordForeground(Observation('topic', [])), isA<Ok>());
    expect(
      await store.recordBackground(
        Observation('topic', ['payment']),
        (ids) => LocalNotification(
          eventId: 'aggregate',
          title: 'Title',
          body: 'Body',
          createdAt: DateTime.utc(2026, 12, 3),
        ),
        owner: owner,
      ),
      isA<Ok>(),
    );
    await store.close();
  }

  /// A worker in another isolate: enters the outbox's section, shows a
  /// notification it authorized after [showAfter], and leaves after [leaveAfter].
  Future<({Future<void> entered, Future<void> shown, Future<void> left})>
  worker(
    _Platform platform, {
    required int showAfter,
    required int leaveAfter,
  }) async {
    final messages = ReceivePort();
    addTearDown(messages.close);
    final entered = Completer<void>(),
        shown = Completer<void>(),
        left = Completer<void>();
    messages.listen((message) {
      switch (message) {
        case 'entered':
          entered.complete();
        // The OS shows what the worker authorized before the transition.
        case 'shown':
          platform.visible.add(99);
          shown.complete();
        case 'left' || 'failed':
          left.complete();
      }
    });
    await Isolate.spawn(_worker, (
      path,
      messages.sendPort,
      showAfter,
      leaveAfter,
    ));
    return (entered: entered.future, shown: shown.future, left: left.future);
  }

  test('startup preserves notifications when Mirage is inactive', () async {
    final platform = _Platform()..visible.add(7);
    final store = PaymentNotificationStore(
      () async => fail('Inactive Mirage must not open the outbox'),
      () async => platform,
      FakeNotificationPolicy(),
    );

    expect(
      await store.withdrawAtStartup(mirageActive: () async => const Ok(false)),
      isA<Ok>(),
    );
    expect(platform.visible, {7});
    expect(platform.cancelledAll, 0);
  });

  test(
    'startup withdraws after an unreadable Mirage state and retries',
    () async {
      await pending();
      final platform = _Platform()..visible.add(7);
      var reads = 0;
      final store = PaymentNotificationStore(
        () async {
          if (++reads <= 2) throw const FileSystemException('unavailable');
          return directory.path;
        },
        () async => platform,
        FakeNotificationPolicy(),
      );
      addTearDown(store.close);

      expect(
        await store.withdrawAtStartup(
          mirageActive: () async =>
              const Err(NotificationsPolicyUnavailableFailure()),
        ),
        isA<Ok>(),
      );
      expect(reads, 4);
      expect(platform.visible, isEmpty);
      expect(await (await store.open()).deliverPending(), isA<Ok>());
      expect(platform.shown, 0);
    },
  );

  test(
    'startup reports failure after three unsuccessful withdrawals',
    () async {
      final platform = _Platform();
      var attempts = 0;
      var available = false;
      final store = PaymentNotificationStore(
        () async {
          if (available) return directory.path;
          attempts++;
          throw const FileSystemException('unavailable');
        },
        () async => platform,
        FakeNotificationPolicy(),
      );
      try {
        expect(
          await store.withdrawAtStartup(
            mirageActive: () async => const Ok(true),
          ),
          isA<Err<void, NotificationsFailure>>().having(
            (result) => result.failure,
            'failure',
            isA<NotificationsStoreUnavailableFailure>(),
          ),
        );
        expect(attempts, 3);
      } finally {
        available = true;
        await store.withdrawAll();
        await store.close();
      }
    },
  );

  test('an unreadable outbox location still clears the screen', () async {
    final platform = _Platform()..visible.add(7);
    final store = PaymentNotificationStore(
      () async => throw const FileSystemException('documents unavailable'),
      () async => platform,
      FakeNotificationPolicy(),
    );

    expect(await store.withdrawAll(), isA<Err>());
    expect(platform.visible, isEmpty);
    expect(PaymentNotificationStore.withdrawalOwed(directory.path), isTrue);

    // The next opening of the outbox withdraws first and settles the debt.
    await pending();
    final later = PaymentNotificationStore(
      () async => directory.path,
      () async => platform,
      FakeNotificationPolicy(),
    );
    addTearDown(later.close);
    expect(await (await later.open()).deliverPending(), isA<Ok>());
    expect(platform.shown, 0);
    expect(PaymentNotificationStore.withdrawalOwed(directory.path), isFalse);
  });

  test('a show a worker finishes after the first cancel is removed before '
      'the withdrawal reports success', () async {
    await pending();
    final platform = _Platform();
    final held = await worker(platform, showAfter: 150, leaveAfter: 300);
    await held.entered;
    // The foreground store is still closed: a cold start while the worker
    // holds the outbox.
    final cold = PaymentNotificationStore(
      () async => directory.path,
      () async => platform,
      FakeNotificationPolicy(),
    );
    addTearDown(cold.close);

    final withdrawn = await cold.withdrawAll(
      retry: const Duration(milliseconds: 50),
    );

    await held.left;
    expect(withdrawn, isA<Ok>());
    expect(platform.visible, isEmpty);
    expect(PaymentNotificationStore.withdrawalOwed(directory.path), isFalse);
    expect(await (await cold.open()).deliverPending(), isA<Ok>());
    expect(platform.shown, 0);
  });

  test('a worker holding past the bound: the screen is kept clear, the '
      'failure is reported and the next opening withdraws', () async {
    await pending();
    final platform = _Platform();
    final held = await worker(platform, showAfter: 200, leaveAfter: 900);
    await held.entered;
    final cold = PaymentNotificationStore(
      () async => directory.path,
      () async => platform,
      FakeNotificationPolicy(),
    );
    addTearDown(cold.close);

    final withdrawn = await cold.withdrawAll(
      wait: const Duration(milliseconds: 400),
      retry: const Duration(milliseconds: 50),
    );

    expect(withdrawn, isA<Err>());
    await held.shown;
    expect(platform.visible, isEmpty, reason: 'cancelled while waiting');
    expect(PaymentNotificationStore.withdrawalOwed(directory.path), isTrue);
    await held.left;

    final later = PaymentNotificationStore(
      () async => directory.path,
      () async => platform,
      FakeNotificationPolicy(),
    );
    addTearDown(later.close);
    expect(await (await later.open()).deliverPending(), isA<Ok>());
    expect(PaymentNotificationStore.withdrawalOwed(directory.path), isFalse);
    expect(platform.shown, 0);
  });

  test('a worker showing after the withdrawal gave up removes its own late '
      'show', () async {
    await pending();
    final platform = _Platform();
    final lock = File('${directory.path}/locked');
    final messages = ReceivePort();
    addTearDown(messages.close);
    final showing = Completer<void>(), done = Completer<void>();
    messages.listen((message) {
      switch (message) {
        case 'showing':
          showing.complete();
        case ('shown', final int id):
          platform.visible.add(id);
        case ('cancel', final int id):
          platform.visible.remove(id);
        case 'done':
          done.complete();
      }
    });
    await Isolate.spawn(_deliveringWorker, (
      path,
      messages.sendPort,
      lock.path,
      directory.path,
    ));
    await showing.future;
    // The transition lands while the worker is inside its show.
    lock.createSync();
    final cold = PaymentNotificationStore(
      () async => directory.path,
      () async => platform,
      FakeNotificationPolicy(),
    );
    addTearDown(cold.close);

    final withdrawn = await cold.withdrawAll(
      wait: const Duration(milliseconds: 200),
      retry: const Duration(milliseconds: 50),
    );
    expect(withdrawn, isA<Err>(), reason: 'the worker outlasted the bound');

    // No store is opened again: the worker alone settles its late show.
    await done.future;
    expect(platform.visible, isEmpty);
  });

  test('a withdrawal behind an in-flight show of this isolate is bounded and '
      'the late show is removed', () async {
    await pending();
    final platform = _Platform()..hold = Completer<void>();
    final policy = FakeNotificationPolicy();
    final outbox = (openForegroundNotificationStore(
      path,
    ) as Ok<NotificationStoreRepository, NotificationsFailure>).value;
    addTearDown(outbox.close);
    final delivering = NotificationsFacade(
      gateway: platform,
      outbox: outbox,
      policy: policy,
    ).deliverPending();
    await platform.showing.future;
    policy.decide = (_) => const Ok(false);
    final store = PaymentNotificationStore(
      () async => directory.path,
      () async => platform,
      policy,
    );
    addTearDown(store.close);

    final clock = Stopwatch()..start();
    final withdrawn = await store.withdrawAll(
      wait: const Duration(milliseconds: 300),
      retry: const Duration(milliseconds: 50),
    );
    expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
    expect(withdrawn, isA<Err>());
    expect(platform.cancelledAll, greaterThan(1), reason: 'kept cancelling');

    platform.hold?.complete();
    expect(await delivering, isA<Ok>());
    expect(platform.visible, isEmpty);
  });

  test('a withdrawal that succeeds owes nothing', () async {
    await pending();
    final platform = _Platform();
    final store = PaymentNotificationStore(
      () async => directory.path,
      () async => platform,
      FakeNotificationPolicy(),
    );
    addTearDown(store.close);

    expect(await store.withdrawAll(), isA<Ok>());
    expect(PaymentNotificationStore.withdrawalOwed(directory.path), isFalse);
    expect(await (await store.open()).deliverPending(), isA<Ok>());
    expect(platform.shown, 0);
  });
}

/// A background worker holding the outbox's exclusive section while it shows
/// what it authorized.
Future<void> _worker((String, SendPort, int, int) args) async {
  final (path, port, showAfter, leaveAfter) = args;
  final store = (openExistingNotificationStore(
    path,
  ) as Ok<NotificationStoreRepository, NotificationsFailure>).value;
  final held = await store.exclusive(() async {
    port.send('entered');
    await Future<void>.delayed(Duration(milliseconds: showAfter));
    port.send('shown');
    await Future<void>.delayed(Duration(milliseconds: leaveAfter - showAfter));
  });
  port.send(held is Ok ? 'left' : 'failed');
  await store.close();
}

/// A background worker delivering the pending aggregate: its show is slow,
/// and its policy reads the lock file, as the real policy reads durable state.
Future<void> _deliveringWorker((String, SendPort, String, String) args) async {
  final (path, port, lockPath, logs) = args;
  log = Logger.replace(directory: Directory(logs));
  final store = (openExistingNotificationStore(
    path,
  ) as Ok<NotificationStoreRepository, NotificationsFailure>).value;
  final facade = NotificationsFacade(
    gateway: _RemoteGateway(port),
    outbox: store,
    policy: _FilePolicy(File(lockPath)),
  );
  await facade.deliverPending();
  await store.close();
  port.send('done');
}

final class _FilePolicy implements NotificationPolicyPort {
  final File lock;
  _FilePolicy(this.lock);

  @override
  Future<Result<bool, NotificationsFailure>> mayNotify(
    NotificationOwner owner,
  ) async => Ok(!lock.existsSync());
}

/// The OS seen from the worker: every effect is reported to the test.
final class _RemoteGateway implements LocalNotificationPort {
  final SendPort port;
  _RemoteGateway(this.port);

  @override
  Future<Result<void, NotificationsFailure>> show(
    LocalNotification notification, {
    required int platformId,
  }) async {
    port.send('showing');
    await Future<void>.delayed(const Duration(milliseconds: 600));
    port.send(('shown', platformId));
    return const Ok(null);
  }

  @override
  Future<Result<void, NotificationsFailure>> cancel(int platformId) async {
    port.send(('cancel', platformId));
    return const Ok(null);
  }

  @override
  Future<Result<void, NotificationsFailure>> cancelAll() async =>
      const Ok(null);

  @override
  Future<Result<void, NotificationsFailure>> initialize() async =>
      const Ok(null);

  @override
  Future<Result<bool, NotificationsFailure>> isEnabled() async =>
      const Ok(true);

  @override
  Future<Result<bool, NotificationsFailure>> requestPermission() async =>
      const Ok(true);

  @override
  Future<Result<void, NotificationsFailure>> openSystemSettings() async =>
      const Ok(null);
}

/// The OS state: what is on screen.
final class _Platform implements LocalNotificationPort {
  final visible = <int>{};
  int cancelledAll = 0;
  int shown = 0;
  final showing = Completer<void>();
  Completer<void>? hold;

  @override
  Future<Result<void, NotificationsFailure>> cancelAll() async {
    cancelledAll++;
    visible.clear();
    return const Ok(null);
  }

  @override
  Future<Result<void, NotificationsFailure>> cancel(int platformId) async {
    visible.remove(platformId);
    return const Ok(null);
  }

  @override
  Future<Result<void, NotificationsFailure>> show(
    LocalNotification notification, {
    required int platformId,
  }) async {
    if (!showing.isCompleted) showing.complete();
    await hold?.future;
    shown++;
    visible.add(platformId);
    return const Ok(null);
  }

  @override
  Future<Result<void, NotificationsFailure>> initialize() async =>
      const Ok(null);

  @override
  Future<Result<bool, NotificationsFailure>> isEnabled() async =>
      const Ok(true);

  @override
  Future<Result<bool, NotificationsFailure>> requestPermission() async =>
      const Ok(true);

  @override
  Future<Result<void, NotificationsFailure>> openSystemSettings() async =>
      const Ok(null);
}
