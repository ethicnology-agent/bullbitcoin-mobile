import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:bull_logger/bull_logger.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifications/notifications.dart';
import 'package:notifications/payment_store.dart';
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

/// The OS state: what is on screen.
final class _Platform implements LocalNotificationPort {
  final visible = <int>{};
  int cancelledAll = 0;
  int shown = 0;

  @override
  Future<Result<void, NotificationsFailure>> cancelAll() async {
    cancelledAll++;
    visible.clear();
    return const Ok(null);
  }

  @override
  Future<Result<void, NotificationsFailure>> cancel(int platformId) async =>
      const Ok(null);

  @override
  Future<Result<void, NotificationsFailure>> show(
    LocalNotification notification, {
    required int platformId,
  }) async {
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
