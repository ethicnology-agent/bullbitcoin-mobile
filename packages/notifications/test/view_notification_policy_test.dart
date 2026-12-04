import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notifications/notifications.dart';
import 'package:notifications/setup.dart';
import 'package:primitives/primitives.dart';

final class _Unavailable extends Failure {
  const _Unavailable();
}

ViewNotificationPolicy<String> _policy(bool allowed) => ViewNotificationPolicy(
  capture: () => 'active',
  holdsWallet: (_, _) async => Ok(allowed),
  holdsSeed: (_, _) async => Ok(allowed),
  readMirageActive: () async => const Ok(true),
);

Future<void> _openBridge(SendPort ready) async {
  await ForegroundNotificationPolicyBridge.open(_policy(false));
  ready.send(null);
}

void main() {
  Matcher permission(bool allowed) => isA<Ok<bool, NotificationsFailure>>()
      .having((result) => result.value, 'allowed', allowed);

  final wallet = WalletNotificationOwner('wallet');
  final fingerprint = Fingerprint('01234567');
  final seed = SeedNotificationOwner(fingerprint);

  test('preserves a bridge that still responds', () async {
    final bridge = await ForegroundNotificationPolicyBridge.open(_policy(true));
    addTearDown(bridge.close);
    await expectLater(
      ForegroundNotificationPolicyBridge.open(_policy(false)),
      throwsStateError,
    );
    const background = BackgroundViewNotificationPolicy(null);
    expect(await background.mayNotify(wallet), permission(true));
  });

  test('replaces a bridge left registered by an exited isolate', () async {
    final ready = ReceivePort();
    final exited = ReceivePort();
    addTearDown(ready.close);
    addTearDown(exited.close);
    final isolate = await Isolate.spawn(
      _openBridge,
      ready.sendPort,
      onExit: exited.sendPort,
    );
    addTearDown(isolate.kill);
    await ready.first;
    isolate.kill();
    await exited.first;

    final bridge = await ForegroundNotificationPolicyBridge.open(_policy(true));
    addTearDown(bridge.close);
    const background = BackgroundViewNotificationPolicy(null);
    expect(await background.mayNotify(wallet), permission(true));
  });

  test('denies a late grant from a replaced foreground port', () async {
    final queried = Completer<void>();
    final grant = Completer<Result<bool, Failure>>();
    final oldBridge = await ForegroundNotificationPolicyBridge.open(
      ViewNotificationPolicy(
        capture: () => 'active',
        holdsWallet: (_, _) {
          queried.complete();
          return grant.future;
        },
        holdsSeed: (_, _) async => const Ok(false),
        readMirageActive: () async => const Ok(true),
      ),
    );
    addTearDown(oldBridge.close);
    const background = BackgroundViewNotificationPolicy(null);
    final decision = background.mayNotify(wallet);
    await queried.future;

    // Reproduce the name handoff without waiting for the stale-port probe.
    expect(
      IsolateNameServer.removePortNameMapping(
        'bull.foreground.notification_policy',
      ),
      isTrue,
    );
    final replacement = await ForegroundNotificationPolicyBridge.open(
      _policy(false),
    );
    addTearDown(replacement.close);
    grant.complete(const Ok(true));

    expect(await decision, permission(false));
  });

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
