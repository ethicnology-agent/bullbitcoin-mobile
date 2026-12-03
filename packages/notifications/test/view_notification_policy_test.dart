import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:notifications/notifications.dart';
import 'package:notifications/setup.dart';
import 'package:primitives/primitives.dart';

final class _Unavailable extends Failure {
  const _Unavailable();
}

void main() {
  Matcher permission(bool allowed) => isA<Ok<bool, NotificationsFailure>>()
      .having((result) => result.value, 'allowed', allowed);

  final wallet = WalletNotificationOwner('wallet');
  final fingerprint = Fingerprint('01234567');
  final seed = SeedNotificationOwner(fingerprint);

  test('consults the captured view for each owner type', () async {
    final policy = ViewNotificationPolicy(
      capture: () => 'active',
      holdsWallet: (view, id) async => Ok(view == 'active' && id == 'wallet'),
      holdsSeed: (view, parent) async =>
          Ok(view == 'active' && parent == fingerprint),
      readMirageActive: () async => throw StateError('A view is open'),
    );

    expect(await policy.mayNotify(wallet), permission(true));
    expect(await policy.mayNotify(seed), permission(true));
    expect(
      await policy.mayNotify(WalletNotificationOwner('other')),
      permission(false),
    );
    expect(
      await policy.mayNotify(SeedNotificationOwner(Fingerprint('89abcdef'))),
      permission(false),
    );
  });

  test('a locked grant is denied when a view opens during the read', () async {
    final mirage = Completer<Result<bool, Failure>>();
    String? active;
    final policy = ViewNotificationPolicy(
      capture: () => active,
      holdsWallet: (_, _) async => const Ok(false),
      holdsSeed: (_, _) async => const Ok(false),
      readMirageActive: () => mirage.future,
    );

    final decision = policy.mayNotify(wallet);
    active = 'opened';
    mirage.complete(const Ok(false));

    expect(await decision, permission(false));
  });

  test('unreadable background state refuses notification permission', () async {
    final policy = BackgroundViewNotificationPolicy(
      () async => const Err(_Unavailable()),
    );

    expect(
      await policy.mayNotify(wallet),
      isA<Err<bool, NotificationsFailure>>().having(
        (error) => error.failure,
        'failure',
        isA<NotificationsPolicyUnavailableFailure>(),
      ),
    );
  });
}
