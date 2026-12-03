import 'dart:async';
import 'dart:io';

import 'package:bb_mobile/app.dart' show confirmStartupNotificationWithdrawal;
import 'package:bb_mobile/session_transition.dart';
import 'package:material_ui/material_ui.dart';
import 'package:bb_mobile/init.dart' show watchMirageNotificationWithdrawal;
import 'package:bb_mobile/view_scope_adapters.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifications/notifications.dart';
import 'package:notifications/setup.dart' show ViewNotificationPolicy;
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';

import 'support/inventory_fixture.dart';
import 'support/notification_withdrawal_fixture.dart';

bool _boolean<F extends Failure>(Result<bool, F> result) =>
    (result as Ok<bool, F>).value;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final owner = WalletNotificationOwner('previous-wallet');
  late Directory directory;
  late InventoryFixture fixture;
  late ActiveViewScope scope;
  late ViewNotificationPolicy<ActiveView> policy;
  late NotificationWithdrawalFixture notifications;

  setUp(() async {
    FakeSecureStoragePlatform().install();
    directory = await Directory.systemTemp.createTemp(
      'mirage-notification-withdrawal-',
    );
    addTearDown(() => directory.delete(recursive: true));
    fixture = await InventoryFixture.open(directory);
    addTearDown(fixture.close);
    scope = fixture.inventory.viewScope;
    policy = viewNotificationPolicy(scope);
    notifications = await NotificationWithdrawalFixture.open(
      directory.path,
      policy,
      owner,
    );
  });

  Future<void> makeSecondView() async {
    final inventory = fixture.inventory;
    final opened = inventory.openedViews ?? fail('Expected opened views');
    final token = scope.capture()?.token ?? fail('Expected an open session');
    expect(
      await opened.administration(token).create(name: 'Second'),
      isA<Ok>(),
    );
  }

  Future<void> watchWithdrawal(ActiveViewScope watchedScope) {
    final withdrawn = Completer<Result<void, NotificationsFailure>>();
    final subscription = watchMirageNotificationWithdrawal(
      watchedScope,
      () async {
        final result = await notifications.store.withdrawAll();
        if (!withdrawn.isCompleted) withdrawn.complete(result);
      },
    );
    addTearDown(subscription.cancel);
    return withdrawn.future.timeout(const Duration(seconds: 10)).then((result) {
      expect(result, isA<Ok>());
    });
  }

  test('Mirage activation clears visible and pending notifications', () async {
    await makeSecondView();
    final withdrawal = watchWithdrawal(scope);
    expect(_boolean(await scope.mirageActive()), isFalse);
    expect(notifications.visible, isNotEmpty);

    expect(await fixture.inventory.setCredential('582039'), isA<Ok>());
    expect(_boolean(await scope.mirageActive()), isTrue);
    await withdrawal;
    await notifications.expectWithdrawn();
  });

  test(
    'startup with Mirage active clears visible and pending notifications',
    () async {
      await makeSecondView();
      expect(await fixture.inventory.setCredential('582039'), isA<Ok>());
      await fixture.inventory.lock();

      final restarted = switch (await SecretsInventory.open(
        file: File('${directory.path}/test-secrets.sqlite'),
        admission: fixture.admission,
        authority: SessionAuthority(),
      )) {
        Ok(:final value) => value,
        Err(:final failure) => fail('Inventory restart failed: $failure'),
      };
      addTearDown(restarted.close);
      expect(restarted.isLocked, isTrue);
      expect(_boolean(await restarted.viewScope.mirageActive()), isTrue);
      expect(notifications.visible, isNotEmpty);

      await watchWithdrawal(restarted.viewScope);
      await notifications.expectWithdrawn();
      expect(
        _boolean(
          await viewNotificationPolicy(restarted.viewScope).mayNotify(owner),
        ),
        isFalse,
      );
    },
  );

  testWidgets(
    'startup waits for notification withdrawal and retries after cancellation fails',
    (tester) async {
      late SecretsInventory restarted;
      late Result<bool, Failure> active;
      await tester.runAsync(() async {
        await makeSecondView();
        expect(await fixture.inventory.setCredential('582039'), isA<Ok>());
        await fixture.inventory.lock();
        restarted = switch (await SecretsInventory.open(
          file: File('${directory.path}/test-secrets.sqlite'),
          admission: fixture.admission,
          authority: SessionAuthority(),
        )) {
          Ok(:final value) => value,
          Err(:final failure) => fail('Inventory restart failed: $failure'),
        };
        addTearDown(restarted.close);
        active = await restarted.viewScope.mirageActive();
        expect(_boolean(active), isTrue);
      });

      final cancellation = Completer<Result<void, NotificationsFailure>>();
      final retry = Completer<Result<void, NotificationsFailure>>();
      var attempts = 0;
      await tester.pumpWidget(
        SessionTransition(
          session: restarted.foregroundSession,
          prepareInitialSession: () => confirmStartupNotificationWithdrawal(
            mirageActive: () async => active,
            withdrawAll: () {
              attempts++;
              return attempts <= 3 ? cancellation.future : retry.future;
            },
          ),
          endSession: () async => fail('No previous session to retire'),
          replace: (_) => fail('No session change'),
          onUnlock: () {},
          builder: (_) =>
              const Text('Wallet session', textDirection: TextDirection.ltr),
        ),
      );
      await tester.pump();
      expect(find.text('Wallet session'), findsNothing);
      expect(attempts, 1);
      expect(notifications.visible, isNotEmpty);

      cancellation.complete(const Err(NotificationsStoreUnavailableFailure()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(attempts, 3);
      expect(find.text('Wallet session'), findsNothing);
      expect(find.text('Oops! Something went wrong'), findsOneWidget);
      expect(notifications.visible, isNotEmpty);

      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(attempts, 4);
      expect(find.text('Wallet session'), findsNothing);
      await tester.runAsync(() async {
        retry.complete(await notifications.store.withdrawAll());
      });
      await tester.pumpAndSettle();
      expect(attempts, 4);
      expect(find.text('Wallet session'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await notifications.expectWithdrawn();
        await notifications.store.close();
      });
    },
  );

  test('a policy read error denies delivery and clears visible and pending notifications', () async {
    await fixture.inventory.lock();
    final withdrawal = watchWithdrawal(scope);
    expect(_boolean(await policy.mayNotify(owner)), isTrue);
    expect(notifications.visible, isNotEmpty);

    await fixture.inventory.removeAccessStateForTesting();
    expect(
      (await policy.mayNotify(owner) as Err).failure,
      isA<NotificationsPolicyUnavailableFailure>(),
    );
    await withdrawal;
    await notifications.expectWithdrawn();

    final facade = await notifications.store.open();
    expect(
      _boolean(
        await facade.surface(
          owner,
          () async => fail('An unreadable policy must deny delivery'),
          remove: () async => fail('No notification should have been shown'),
        ),
      ),
      isFalse,
    );
  });
}
