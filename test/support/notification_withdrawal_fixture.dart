import 'package:flutter_test/flutter_test.dart';
import 'package:notifications/notifications.dart';
import 'package:notifications/payment_store.dart';
import 'package:notifications/setup.dart';
import 'package:primitives/primitives.dart';

final class NotificationWithdrawalFixture {
  final PaymentNotificationStore store;
  final NotificationStoreRepository _outbox;
  final _NotificationPlatform _platform;

  NotificationWithdrawalFixture._(this.store, this._outbox, this._platform);

  static Future<NotificationWithdrawalFixture> open(
    String directory,
    NotificationPolicyPort policy,
    NotificationOwner owner,
  ) async {
    final platform = _NotificationPlatform();
    final store = PaymentNotificationStore(
      () async => directory,
      () async => platform,
      policy,
    );
    addTearDown(store.close);
    final outbox = switch (openForegroundNotificationStore(
      '$directory/$paymentNotificationOutboxFilename',
    )) {
      Ok(:final value) => value,
      Err(:final failure) => fail('Outbox failed: $failure'),
    };
    addTearDown(outbox.close);
    expect(await outbox.recordForeground(Observation('wallet', [])), isA<Ok>());
    expect(
      await outbox.recordBackground(
        Observation('wallet', ['payment']),
        (_) => LocalNotification(
          eventId: 'waiting',
          title: 'Wallet payment',
          body: 'New payment',
          createdAt: DateTime.utc(2026),
        ),
        owner: owner,
      ),
      isA<Ok<BackgroundObservation, NotificationsFailure>>().having(
        (result) => result.value,
        'outcome',
        BackgroundObservation.enqueued,
      ),
    );
    return NotificationWithdrawalFixture._(store, outbox, platform);
  }

  Set<int> get visible => _platform.visible;

  Future<void> expectWithdrawn() async {
    expect(visible, isEmpty);
    expect(
      await _outbox.claimNext(),
      isA<Ok<ClaimedNotification?, NotificationsFailure>>().having(
        (result) => result.value,
        'claim',
        isNull,
      ),
    );
  }
}

final class _NotificationPlatform extends Fake
    implements LocalNotificationPort {
  final visible = {7};

  @override
  Future<Result<void, NotificationsFailure>> cancelAll() async {
    visible.clear();
    return const Ok(null);
  }
}
