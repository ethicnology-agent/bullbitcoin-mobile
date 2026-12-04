import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifications/notifications.dart';
import 'package:notifications/src/data/flutter_local_notification_gateway.dart';
import 'package:primitives/primitives.dart';

class _Android extends AndroidFlutterLocalNotificationsPlugin {
  bool? appEnabled = true;
  bool? granted = true;
  Object? failure;
  List<AndroidNotificationChannel>? channels = const [];

  @override
  Future<bool?> areNotificationsEnabled() async {
    final error = failure;
    if (error != null) throw error;
    return appEnabled;
  }

  @override
  Future<List<AndroidNotificationChannel>?> getNotificationChannels() async =>
      channels;

  @override
  Future<bool?> requestNotificationsPermission() async => granted;

  final cancelled = <int>[];
  int cancelledAll = 0;

  @override
  Future<void> cancel({required int id, String? tag}) async {
    final error = failure;
    if (error != null) throw error;
    cancelled.add(id);
  }

  @override
  Future<void> cancelAll() async {
    final error = failure;
    if (error != null) throw error;
    cancelledAll++;
  }
}

Matcher _ok(bool value) => isA<Ok<bool, NotificationsFailure>>().having(
  (r) => r.value,
  'value',
  value,
);

void main() {
  late _Android android;
  final gateway = FlutterLocalNotificationGateway(
    channelId: 'payments',
    channelName: 'Payments',
    androidIconResource: 'ic_notification',
  );

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    android = _Android();
    FlutterLocalNotificationsPlatform.instance = android;
  });

  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('a blocked payment channel reports notifications as hidden', () async {
    android.channels = const [
      AndroidNotificationChannel(
        'payments',
        'Payments',
        importance: Importance.none,
      ),
    ];

    expect(await gateway.isEnabled(), _ok(false));
  });

  test(
    'an allowed app with no channel yet reports notifications shown',
    () async {
      expect(await gateway.isEnabled(), _ok(true));
    },
  );

  test('another blocked channel does not hide payments', () async {
    android.channels = const [
      AndroidNotificationChannel('other', 'Other', importance: Importance.none),
      AndroidNotificationChannel('payments', 'Payments'),
    ];

    expect(await gateway.isEnabled(), _ok(true));
  });

  test(
    'plugin exceptions become failures but programming errors propagate',
    () async {
      android.failure = Exception('private platform detail');
      expect(await gateway.isEnabled(), isA<Err>());
      android.failure = StateError('programming error');
      await expectLater(gateway.isEnabled(), throwsStateError);
    },
  );

  test('a disabled app reports notifications as hidden', () async {
    android.appEnabled = false;

    expect(await gateway.isEnabled(), _ok(false));
  });

  test('an undetermined status is a failure, never a permission', () async {
    android.appEnabled = null;
    android.granted = null;

    final undetermined = isA<Err<bool, NotificationsFailure>>().having(
      (r) => r.failure,
      'failure',
      isA<NotificationsPermissionUndeterminedFailure>(),
    );
    expect(await gateway.isEnabled(), undetermined);
    expect(await gateway.requestPermission(), undetermined);
  });

  test('cancel removes one notification and cancelAll every one', () async {
    expect(await gateway.cancel(7), isA<Ok<void, NotificationsFailure>>());
    expect(await gateway.cancelAll(), isA<Ok<void, NotificationsFailure>>());

    expect(android.cancelled, [7]);
    expect(android.cancelledAll, 1);
  });

  test('a platform failure to cancel is a gateway failure', () async {
    android.failure = PlatformException(code: 'error');

    expect(
      await gateway.cancel(7),
      isA<Err<void, NotificationsFailure>>().having(
        (r) => r.failure,
        'failure',
        isA<NotificationsGatewayFailure>(),
      ),
    );
    expect(
      await gateway.cancelAll(),
      isA<Err<void, NotificationsFailure>>().having(
        (r) => r.failure,
        'failure',
        isA<NotificationsGatewayFailure>(),
      ),
    );
  });
}
