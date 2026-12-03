import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:bull_logger/bull_logger.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifications/notifications.dart';
import 'package:primitives/primitives.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:notifications/src/data/notification_owner_mapper.dart';
import 'package:notifications/testing.dart';

import 'notifications_test.dart' show FakeGateway;

final alice = WalletNotificationOwner('alice');
final bob = WalletNotificationOwner('bob');
final ark = SeedNotificationOwner(Fingerprint('0a1b2c3d'));

LocalNotification _aggregate(List<String> ids) => LocalNotification(
  eventId: 'aggregate-${ids.join(',')}',
  title: 'Title',
  body: 'Body',
  createdAt: DateTime.utc(2026, 12, 3),
);

void main() {
  late Directory directory;
  late NotificationStoreRepository outbox;
  late FakeGateway gateway;
  late FakeNotificationPolicy policy;
  late NotificationsFacade facade;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('notification_policy_');
    log = Logger.replace(directory: directory);
    outbox = (openForegroundNotificationStore(
      '${directory.path}/notifications.sqlite',
    ) as Ok<NotificationStoreRepository, NotificationsFailure>).value;
    gateway = FakeGateway();
    policy = FakeNotificationPolicy();
    facade = NotificationsFacade(
      gateway: gateway,
      outbox: outbox,
      policy: policy,
    );
  });

  tearDown(() async {
    await log.flush();
    await outbox.close();
    directory.deleteSync(recursive: true);
  });

  Future<BackgroundObservation> observe(
    NotificationOwner owner,
    List<String> ids,
  ) async {
    final topic = NotificationOwnerMapper.encode(owner);
    expect(await outbox.recordForeground(Observation(topic, [])), isA<Ok>());
    final result = await facade.recordBackground(
      Observation(topic, ids),
      _aggregate,
      owner: owner,
    );
    return (result as Ok<BackgroundObservation, NotificationsFailure>).value;
  }

  group('creation', () {
    test('a refused owner records silently and never surfaces later', () async {
      policy.decide = (_) => const Ok(false);

      expect(
        await observe(alice, ['payment']),
        BackgroundObservation.recordedSilently,
      );
      expect(await facade.deliverPending(), isA<Ok>());
      expect(gateway.shownIds, isEmpty);

      // Unlocking later, or seeing the same payment again, replays nothing.
      policy.decide = (_) => const Ok(true);
      expect(
        await observe(alice, ['payment']),
        BackgroundObservation.nothingNew,
      );
      expect(await facade.deliverPending(), isA<Ok>());
      expect(gateway.shownIds, isEmpty);
    });

    test('an unreadable policy refuses, like a no', () async {
      policy.decide = (_) => const Err(NotificationsPolicyUnavailableFailure());

      expect(
        await observe(ark, ['payment']),
        BackgroundObservation.recordedSilently,
      );
      policy.decide = (_) => const Ok(true);
      expect(await facade.deliverPending(), isA<Ok>());
      expect(gateway.shownIds, isEmpty);
    });

    test('the policy is asked about the event owner', () async {
      expect(await observe(ark, ['payment']), BackgroundObservation.enqueued);
      expect(policy.asked, [ark]);
    });
  });

  group('delivery', () {
    test('only the owners the policy lets surface are shown', () async {
      expect(await observe(alice, ['a']), BackgroundObservation.enqueued);
      expect(await observe(bob, ['b']), BackgroundObservation.enqueued);
      // The active view now holds only alice.
      policy.decide = (owner) => Ok(owner == alice);

      expect(await facade.deliverPending(), isA<Ok>());
      expect(gateway.shownIds, hasLength(1));

      // Bob's aggregate was settled unshown: switching to bob's view later
      // surfaces nothing.
      policy.decide = (_) => const Ok(true);
      expect(await facade.deliverPending(), isA<Ok>());
      expect(gateway.shownIds, hasLength(1));
    });

    test('a pending aggregate is refused once Mirage locks the app', () async {
      expect(await observe(alice, ['a']), BackgroundObservation.enqueued);
      policy.decide = (_) => const Ok(false);

      expect(await facade.deliverPending(), isA<Ok>());
      expect(gateway.shownIds, isEmpty);
      expect((await outbox.claimNext() as Ok).value, isNull);
    });

    test('an unreadable policy drops the aggregate and says so', () async {
      expect(await observe(alice, ['a']), BackgroundObservation.enqueued);
      policy.decide = (_) => const Err(NotificationsPolicyUnavailableFailure());

      final result = await facade.deliverPending();

      expect(
        result,
        isA<Err<void, NotificationsFailure>>().having(
          (r) => r.failure,
          'failure',
          isA<NotificationsPolicyUnavailableFailure>(),
        ),
      );
      expect(gateway.shownIds, isEmpty);
      policy.decide = (_) => const Ok(true);
      expect(await facade.deliverPending(), isA<Ok>());
      expect(gateway.shownIds, isEmpty);
    });

    test('a withdrawal waits for a show decided before it, then removes '
        'it', () async {
      expect(await observe(alice, ['a']), BackgroundObservation.enqueued);
      final ordered = _OrderedGateway();
      facade = NotificationsFacade(
        gateway: ordered,
        outbox: outbox,
        policy: policy,
      );
      ordered.holdShow = Completer<void>();

      final delivering = facade.deliverPending();
      await ordered.showing.future;
      // The lock lands now: the policy changes, then the hook runs.
      policy.decide = (_) => const Ok(false);
      var withdrawn = false;
      final withdrawal = facade.withdrawAll().whenComplete(
        () => withdrawn = true,
      );
      await pumpEventQueue();
      expect(withdrawn, isFalse, reason: 'the show in flight goes first');

      ordered.holdShow?.complete();
      expect(await delivering, isA<Ok>());
      expect(await withdrawal, isA<Ok>());

      // The show reads the policy again and removes itself; the withdrawal
      // then removes everything.
      expect(ordered.events, ['show', 'cancel', 'cancelAll']);
      // Nothing authorized before the withdrawal is displayed after it.
      expect(
        await observe(alice, ['b']),
        BackgroundObservation.recordedSilently,
      );
      expect(await facade.deliverPending(), isA<Ok>());
      expect(ordered.events, ['show', 'cancel', 'cancelAll']);
    });

    test('a decision taken while a withdrawal is queued reads the new '
        'state', () async {
      expect(await observe(alice, ['a']), BackgroundObservation.enqueued);
      final ordered = _OrderedGateway();
      facade = NotificationsFacade(
        gateway: ordered,
        outbox: outbox,
        policy: policy,
      );
      policy.decide = (_) => const Ok(false);

      final withdrawal = facade.withdrawAll();
      final delivering = facade.deliverPending();

      expect(await withdrawal, isA<Ok>());
      expect(await delivering, isA<Ok>());
      expect(ordered.events, ['cancelAll']);
    });

    test('a withdrawal from another isolate waits for the section it '
        'holds', () async {
      final path = '${directory.path}/notifications.sqlite';
      final messages = ReceivePort();
      addTearDown(messages.close);
      final events = StreamIterator(messages);
      await Isolate.spawn(_holdSection, (path, messages.sendPort, 300));
      expect(await events.moveNext(), isTrue);
      expect(events.current, 'entered');

      final withdrawn = await facade.withdrawAll();
      final returnedAt = DateTime.now().microsecondsSinceEpoch;

      expect(withdrawn, isA<Ok>());
      expect(await events.moveNext(), isTrue);
      final leftAt = events.current as int;
      expect(returnedAt, greaterThanOrEqualTo(leftAt));
    });

    test('waiting for another isolate never blocks this one', () async {
      final path = '${directory.path}/notifications.sqlite';
      final messages = ReceivePort();
      addTearDown(messages.close);
      final events = StreamIterator(messages);
      await Isolate.spawn(_holdSection, (path, messages.sendPort, 500));
      expect(await events.moveNext(), isTrue);
      var ticks = 0;
      final clock = Timer.periodic(
        const Duration(milliseconds: 20),
        (_) => ticks++,
      );
      addTearDown(clock.cancel);

      expect(await facade.withdrawAll(), isA<Ok>());

      clock.cancel();
      expect(ticks, greaterThanOrEqualTo(5), reason: 'the event loop ran');
      expect(facade.withdrawalOwed, isFalse);
    });

    test('a withdrawal that cannot enter stays owed and is done first by '
        'the next call', () async {
      expect(await observe(alice, ['a']), BackgroundObservation.enqueued);
      final path = '${directory.path}/notifications.sqlite';
      final messages = ReceivePort();
      addTearDown(messages.close);
      final events = StreamIterator(messages);
      await Isolate.spawn(_holdSection, (path, messages.sendPort, 600));
      expect(await events.moveNext(), isTrue);

      final failed = await facade.withdrawAll(
        wait: const Duration(milliseconds: 100),
      );

      expect(failed, isA<Err>());
      expect(facade.withdrawalOwed, isTrue);
      expect(gateway.cancelledAll, 0);
      expect(await events.moveNext(), isTrue, reason: 'the holder left');

      // The next delivery withdraws first: the old aggregate never shows.
      expect(await facade.deliverPending(), isA<Ok>());
      expect(gateway.cancelledAll, 1);
      expect(gateway.shownIds, isEmpty);
      expect(facade.withdrawalOwed, isFalse);
    });

    test('a late show whose removal fails stays owed and is removed by the '
        'next delivery', () async {
      expect(await observe(alice, ['a']), BackgroundObservation.enqueued);
      final platform = _FlakyCancelPlatform()..failCancels = 1;
      facade = NotificationsFacade(
        gateway: platform,
        outbox: outbox,
        policy: policy,
      );
      var answers = 0;
      // Allowed when decided, refused once shown: a transition landed.
      policy.decide = (_) => Ok(answers++ == 0);

      expect(await facade.deliverPending(), isA<Err>());
      expect(platform.visible, hasLength(1), reason: 'the removal failed');
      final db = sqlite3.open('${directory.path}/notifications.sqlite');
      addTearDown(db.close);
      expect(db.select('SELECT state FROM outbox').map((row) => row['state']), [
        'cancel_owed',
      ], reason: 'kept with its pending row, never shown again');

      // The same facade, no store reopened: the next delivery removes it.
      expect(await facade.deliverPending(), isA<Ok>());
      expect(platform.visible, isEmpty);
      expect(platform.shows, 1);
      expect(db.select('SELECT 1 FROM outbox'), isEmpty);
    });

    test('a withdrawal settles an owed removal', () async {
      expect(await observe(alice, ['a']), BackgroundObservation.enqueued);
      final platform = _FlakyCancelPlatform()..failCancels = 1;
      facade = NotificationsFacade(
        gateway: platform,
        outbox: outbox,
        policy: policy,
      );
      var answers = 0;
      policy.decide = (_) => Ok(answers++ == 0);
      expect(await facade.deliverPending(), isA<Err>());

      expect(await facade.withdrawAll(), isA<Ok>());

      expect(platform.visible, isEmpty);
      final db = sqlite3.open('${directory.path}/notifications.sqlite');
      addTearDown(db.close);
      expect(db.select('SELECT 1 FROM outbox'), isEmpty);
    });

    test('an aggregate whose owner is unreadable is never shown', () async {
      expect(await observe(alice, ['a']), BackgroundObservation.enqueued);
      sqlite3.open('${directory.path}/notifications.sqlite')
        ..execute("UPDATE outbox SET owner = 'unknown'")
        ..close();

      expect(await facade.deliverPending(), isA<Err>());
      expect(gateway.shownIds, isEmpty);
      expect(policy.asked, [alice]);
    });
  });

  group('withdrawal', () {
    test(
      'pending aggregates are deleted and every notification removed',
      () async {
        expect(await observe(alice, ['a']), BackgroundObservation.enqueued);
        expect(await observe(ark, ['b']), BackgroundObservation.enqueued);

        expect(await facade.withdrawAll(), isA<Ok>());

        expect(gateway.cancelledAll, 1);
        expect(await facade.deliverPending(), isA<Ok>());
        expect(gateway.shownIds, isEmpty);
        // The events stay observed: nothing of them surfaces later.
        expect(await observe(alice, ['a']), BackgroundObservation.nothingNew);
      },
    );
  });

  group('owners', () {
    test('round-trip through their stored form', () {
      for (final owner in [alice, ark, WalletNotificationOwner('a:b')]) {
        expect(
          NotificationOwnerMapper.decode(NotificationOwnerMapper.encode(owner)),
          owner,
        );
      }
    });

    test('an unknown or malformed owner is not read as one', () {
      for (final value in [
        '',
        'wallet:',
        ':alice',
        'view:alice',
        'seed:0A1B2C3D',
        'seed:0a1b',
      ]) {
        expect(NotificationOwnerMapper.decode(value), isNull, reason: value);
      }
    });
  });
}

/// Another isolate's delivery: holds the store's exclusive section for a
/// while, then reports when it left it.
Future<void> _holdSection((String, SendPort, int) args) async {
  final (path, port, milliseconds) = args;
  final store = (openExistingNotificationStore(
    path,
  ) as Ok<NotificationStoreRepository, NotificationsFailure>).value;
  final held = await store.exclusive(() async {
    port.send('entered');
    await Future<void>.delayed(Duration(milliseconds: milliseconds));
  });
  port.send(held is Ok ? DateTime.now().microsecondsSinceEpoch : 'failed');
  await store.close();
}

final class _OrderedGateway implements LocalNotificationPort {
  final events = <String>[];
  final showing = Completer<void>();
  Completer<void>? holdShow;

  @override
  Future<Result<void, NotificationsFailure>> show(
    LocalNotification notification, {
    required int platformId,
  }) async {
    events.add('show');
    if (!showing.isCompleted) showing.complete();
    await holdShow?.future;
    return const Ok(null);
  }

  @override
  Future<Result<void, NotificationsFailure>> cancel(int platformId) async {
    events.add('cancel');
    return const Ok(null);
  }

  @override
  Future<Result<void, NotificationsFailure>> cancelAll() async {
    events.add('cancelAll');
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

/// The OS, whose first [failCancels] removals fail.
final class _FlakyCancelPlatform implements LocalNotificationPort {
  final visible = <int>{};
  int failCancels = 0;
  int shows = 0;

  @override
  Future<Result<void, NotificationsFailure>> show(
    LocalNotification notification, {
    required int platformId,
  }) async {
    shows++;
    visible.add(platformId);
    return const Ok(null);
  }

  @override
  Future<Result<void, NotificationsFailure>> cancel(int platformId) async {
    if (failCancels > 0) {
      failCancels--;
      return const Err(NotificationsGatewayFailure());
    }
    visible.remove(platformId);
    return const Ok(null);
  }

  @override
  Future<Result<void, NotificationsFailure>> cancelAll() async {
    visible.clear();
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
