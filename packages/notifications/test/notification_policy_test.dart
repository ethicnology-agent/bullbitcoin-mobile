import 'dart:io';

import 'package:bull_logger/bull_logger.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifications/notifications.dart';
import 'package:primitives/primitives.dart';
import 'package:sqlite3/sqlite3.dart';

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
    final topic = owner.encoded;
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

    test('a change between the decision and the show removes it', () async {
      expect(await observe(alice, ['a']), BackgroundObservation.enqueued);
      var answers = 0;
      // Allowed when claimed, refused by the time it is on screen.
      policy.decide = (_) => Ok(answers++ == 0);

      expect(await facade.deliverPending(), isA<Ok>());

      expect(gateway.shownIds, hasLength(1));
      expect(gateway.cancelledIds, gateway.shownIds);
      expect((await outbox.claimNext() as Ok).value, isNull);
    });

    test('a withdrawal racing a delivery leaves nothing on screen', () async {
      expect(await observe(alice, ['a']), BackgroundObservation.enqueued);
      // The lock lands while the delivery reads the policy: it answers from
      // the state before the lock, then the integrator's hook runs, then the
      // delivery shows what it decided.
      final racing = _RacingPolicy(() => facade.withdrawAll());
      facade = NotificationsFacade(
        gateway: gateway,
        outbox: outbox,
        policy: racing,
      );

      final delivered = await facade.deliverPending();

      expect(racing.withdrawn, isA<Ok>());
      expect(gateway.cancelledAll, 1);
      // Shown after the withdrawal, then removed by the re-read.
      expect(gateway.shownIds, hasLength(1));
      expect(gateway.cancelledIds, gateway.shownIds);
      // The withdrawal took the claim: the delivery reports it lost.
      expect(
        delivered,
        isA<Err<void, NotificationsFailure>>().having(
          (r) => r.failure,
          'failure',
          isA<NotificationsClaimLostFailure>(),
        ),
      );
      expect((await outbox.claimNext() as Ok).value, isNull);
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
    test('round-trip through their persisted form', () {
      for (final owner in [alice, ark, WalletNotificationOwner('a:b')]) {
        expect(NotificationOwner.decode(owner.encoded), owner);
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
        expect(NotificationOwner.decode(value), isNull, reason: value);
      }
    });
  });
}

/// Answers yes once, as read before a lock, while the lock and its hook land;
/// every later read sees the lock.
final class _RacingPolicy implements NotificationPolicyPort {
  final Future<Result<void, NotificationsFailure>> Function() _withdraw;
  Result<void, NotificationsFailure>? withdrawn;
  var _locked = false;

  _RacingPolicy(this._withdraw);

  @override
  Future<Result<bool, NotificationsFailure>> mayNotify(
    NotificationOwner owner,
  ) async {
    if (_locked) return const Ok(false);
    _locked = true;
    withdrawn = await _withdraw();
    return const Ok(true);
  }
}
