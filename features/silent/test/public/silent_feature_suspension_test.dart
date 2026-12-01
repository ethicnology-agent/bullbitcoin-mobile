import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show InstallationWideStores;
import 'package:silent/src/data/bwk_sp_account_repository.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/silent_feature.dart';
import 'package:silent/src/watchers/sp_electrum_reconnect_watcher.dart';
import 'package:silent/src/watchers/sp_tip_watcher.dart';

class _Account extends Fake implements BwkSpAccountRepository {
  var depth = 0;
  var disposes = 0;
  final stop = Completer<Result<void, SilentFailure>>();

  @override
  void beginTeardown() => depth++;

  @override
  void endTeardown() {
    if (depth > 0) depth--;
  }

  @override
  bool get teardownInProgress => depth > 0;

  @override
  Future<Result<void, SilentFailure>> dispose() {
    disposes++;
    return stop.future;
  }
}

class _Tip extends Fake implements SpTipWatcher {
  var starts = 0;
  var disposes = 0;

  @override
  void start() => starts++;

  @override
  Future<void> dispose() async => disposes++;
}

class _Reconnect extends Fake implements SpElectrumReconnectWatcher {
  var starts = 0;
  var disposes = 0;

  @override
  void start() => starts++;

  @override
  Future<void> dispose() async => disposes++;
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  late _Account account;
  late _Tip tip;
  late _Reconnect reconnect;
  late SilentFeature feature;

  setUp(() {
    account = _Account();
    tip = _Tip();
    reconnect = _Reconnect();
    final services = GetIt.asNewInstance()
      ..registerSingleton<BwkSpAccountRepository>(account)
      ..registerSingleton<SpTipWatcher>(tip)
      ..registerSingleton<SpElectrumReconnectWatcher>(reconnect);
    feature = SilentFeature.forTesting(services)..startForegroundWatchers();
  });

  test(
    'suspend refuses a new account at once and confirms after the stop',
    () async {
      var confirmed = false;
      final suspending = feature.suspend().whenComplete(() => confirmed = true);
      expect(
        account.teardownInProgress,
        isTrue,
        reason: 'revoked before any await',
      );
      await _settle();
      expect(confirmed, isFalse);
      expect(tip.disposes, 1);
      expect(reconnect.disposes, 1);
      expect(account.disposes, 1);

      account.stop.complete(const Ok(null));
      await suspending;
      expect(confirmed, isTrue);
      expect(
        account.teardownInProgress,
        isTrue,
        reason: 'still closed until resume',
      );
    },
  );

  test('resume reopens once and restarts the watchers it stopped', () async {
    final suspending = feature.suspend();
    account.stop.complete(const Ok(null));
    await suspending;

    feature.resume();
    feature.resume();
    expect(account.teardownInProgress, isFalse);
    expect(tip.starts, 2, reason: 'first start plus one restart');
    expect(reconnect.starts, 2);
  });

  test('resume before the stop is confirmed changes nothing', () async {
    final suspending = feature.suspend();
    feature.resume();
    expect(account.teardownInProgress, isTrue);
    expect(tip.starts, 1);
    account.stop.complete(const Ok(null));
    await suspending;
  });

  test('a stop that fails keeps the account closed and reports it', () async {
    final suspending = feature.suspend();
    account.stop.complete(const Err(SilentSessionBusy('stuck')));
    await expectLater(suspending, throwsStateError);
    feature.resume();
    expect(account.teardownInProgress, isTrue);
  });

  group('installation-wide stores (R3)', () {
    test('turning them off stops the live session, and a later resume '
        'restarts nothing', () async {
      final stores = _Stores();
      addTearDown(stores.controller.close);
      feature.followInstallation(stores);
      await _settle();

      stores.controller.add(false);
      await _settle();
      expect(account.depth, 0, reason: 'stores still on: nothing stops');

      stores.controller.add(true);
      await _settle();
      expect(account.depth, 1);
      expect((tip.disposes, reconnect.disposes), (1, 1));

      account.stop.complete(const Ok(null));
      await _settle();
      feature.resume();
      feature.startForegroundWatchers();

      expect(account.depth, 1, reason: 'the account stays torn down');
      expect((tip.starts, reconnect.starts), (1, 1));
      expect(feature.foregroundWatchersStarted, isFalse);
    });

    test('turning them back on lets the session resume', () async {
      final stores = _Stores();
      addTearDown(stores.controller.close);
      feature.followInstallation(stores);
      stores.controller.add(true);
      await _settle();
      expect(account.depth, 1);

      account.stop.complete(const Ok(null));
      stores.controller.add(false);
      await _settle();

      expect(account.depth, 0, reason: 'the account may open again');
      expect((tip.starts, reconnect.starts), (2, 2));
      expect(feature.foregroundWatchersStarted, isTrue);
    });

    test('stores already off at mount stop the session at once', () async {
      final stores = _Stores(off: true);
      addTearDown(stores.controller.close);
      feature.followInstallation(stores);
      await _settle();

      expect(account.depth, 1);
      expect(feature.foregroundWatchersStarted, isFalse);
    });

    test('a failed stop is logged, never thrown into the zone', () async {
      final stores = _Stores();
      addTearDown(stores.controller.close);
      feature.followInstallation(stores);
      stores.controller.add(true);
      await _settle();

      account.stop.complete(const Err(SilentUnexpected('stop failed')));
      await _settle();

      expect(account.disposes, 1);
    });
  });

  testWidgets('a Silent Payments path leads home while the stores are off, '
      'before any setup read', (tester) async {
    final services = GetIt.asNewInstance()
      ..registerSingleton<InstallationWideStores>(_Stores(off: true));
    final gated = SilentFeature.forTesting(
      services,
      readRouteAccess: (_) =>
          (environment: null, isSuperuser: true, isDevModeEnabled: true),
    );
    late BuildContext context;
    await tester.pumpWidget(
      Builder(
        builder: (built) {
          context = built;
          return const SizedBox();
        },
      ),
    );

    expect(await gated.redirect(context, '/sp-settings'), '/');
    expect(await gated.redirect(context, '/elsewhere'), isNull);
  });
}

final class _Stores implements InstallationWideStores {
  final bool _off;
  final controller = StreamController<bool>.broadcast();

  _Stores({this._off = false});

  @override
  Future<bool> off() async => _off;

  @override
  Stream<bool> get changes => controller.stream;
}
