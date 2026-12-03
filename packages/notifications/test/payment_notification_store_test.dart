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

  test('a cold withdrawal that cannot open the store still clears the '
      'screen and stays owed until the next opening', () async {
    await pending();
    final platform = _Platform();
    final messages = ReceivePort();
    addTearDown(messages.close);
    final events = StreamIterator(messages);
    await Isolate.spawn(_holdSection, (path, messages.sendPort, 600));
    expect(await events.moveNext(), isTrue);

    // The foreground store is still closed: this withdrawal opens it while a
    // worker holds the store.
    final cold = PaymentNotificationStore(
      () async => directory.path,
      () async => platform,
      FakeNotificationPolicy(),
    );
    addTearDown(cold.close);
    final withdrawn = await cold.withdrawAll();

    expect(withdrawn, isA<Err>());
    expect(platform.cancelledAll, 1, reason: 'the screen is cleared anyway');
    expect(PaymentNotificationStore.withdrawalOwed(directory.path), isTrue);
    expect(await events.moveNext(), isTrue, reason: 'the worker left');

    // Another store instance, opened later, withdraws first: the aggregate
    // authorized before the transition never shows.
    final later = PaymentNotificationStore(
      () async => directory.path,
      () async => platform,
      FakeNotificationPolicy(),
    );
    addTearDown(later.close);
    final facade = await later.open();
    expect(PaymentNotificationStore.withdrawalOwed(directory.path), isFalse);
    expect(platform.cancelledAll, 2);
    expect(await facade.deliverPending(), isA<Ok>());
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

/// A background worker holding the outbox's exclusive section.
Future<void> _holdSection((String, SendPort, int) args) async {
  final (path, port, milliseconds) = args;
  final store = (openExistingNotificationStore(
    path,
  ) as Ok<NotificationStoreRepository, NotificationsFailure>).value;
  final held = await store.exclusive(() async {
    port.send('entered');
    await Future<void>.delayed(Duration(milliseconds: milliseconds));
  });
  port.send(held is Ok ? 'left' : 'failed');
  await store.close();
}

final class _Platform implements LocalNotificationPort {
  int cancelledAll = 0;
  int shown = 0;

  @override
  Future<Result<void, NotificationsFailure>> cancelAll() async {
    cancelledAll++;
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
