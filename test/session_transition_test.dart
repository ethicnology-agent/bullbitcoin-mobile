import 'dart:async';
import 'dart:io';

import 'package:bb_mobile/app.dart' show retireSessionHooks;
import 'package:bb_mobile/session_transition.dart';
import 'package:bb_mobile/view_scope_adapters.dart';
import 'package:notifications/notifications.dart'
    show NotificationsStoreUnavailableFailure, WalletNotificationOwner;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';
import 'package:silent/silent.dart' show SilentSessionBusy;
import 'package:startup/startup.dart'
    show
        ForegroundWalletStartup,
        SessionEngine,
        SessionEngines,
        SessionRetirementErrorScreen;

import 'support/inventory_fixture.dart';
import 'support/notification_withdrawal_fixture.dart';

Future<InventoryFixture> _openInventory(WidgetTester tester) async {
  late InventoryFixture fixture;
  await tester.runAsync(() async {
    FakeSecureStoragePlatform().install();
    final directory = await Directory.systemTemp.createTemp(
      'session-transition-',
    );
    addTearDown(() => directory.delete(recursive: true));
    fixture = await InventoryFixture.open(directory);
    addTearDown(fixture.close);
  });
  return fixture;
}

void main() {
  testWidgets('switch withdraws notifications and retires the detail '
      'before the new home; lock retires the replacement', (tester) async {
    late InventoryFixture fixture;
    late ViewSummary second;
    late NotificationWithdrawalFixture notifications;
    await tester.runAsync(() async {
      FakeSecureStoragePlatform().install();
      final directory = await Directory.systemTemp.createTemp(
        'session-transition-',
      );
      addTearDown(() => directory.delete(recursive: true));
      fixture = await InventoryFixture.open(directory);
      addTearDown(fixture.close);
      const walletId = 'wpkh([01234567/84h/1h/0h])';
      await fixture.addPublicWallet(id: walletId, network: 'bitcoinTestnet');
      notifications = await NotificationWithdrawalFixture.open(
        directory.path,
        viewNotificationPolicy(fixture.inventory.viewScope),
        WalletNotificationOwner(walletId),
      );
      final opened = fixture.inventory.openedViews;
      final token = fixture.inventory.foregroundSession.capture();
      if (opened == null || token == null) fail('fixture did not open');
      second =
          (await opened.administration(token).create(name: 'Second')
                  as Ok<ViewSummary, Failure>)
              .value;
    });
    final inventory = fixture.inventory;
    final session = inventory.foregroundSession;
    final old = session.capture();
    if (old == null) fail('fixture did not open');
    var retirements = 0;
    var done = Completer<void>();
    var disposed = false;

    GoRouter makeRouter({bool locked = false}) => GoRouter(
      initialLocation: locked ? '/unlock' : '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => Text('Home ${inventory.activeView?.value}'),
        ),
        GoRoute(
          path: '/detail',
          builder: (_, _) => _Detail(onDispose: () => disposed = true),
        ),
        GoRoute(path: '/unlock', builder: (_, _) => const Text('Unlock')),
      ],
    );

    var router = makeRouter();
    addTearDown(() => router.dispose());
    await tester.pumpWidget(
      SessionTransition(
        session: session,
        endSession: () async {
          retirements++;
          await retireSessionHooks(
            stopEngines: () async {},
            closeSilent: () async => const Ok(null),
            withdrawNotifications: () async {
              await done.future;
              return notifications.store.withdrawAll();
            },
          );
        },
        replace: (locked) {
          expect(disposed, isTrue);
          expect(notifications.visible, isEmpty);
          router.dispose();
          router = makeRouter(locked: locked);
        },
        onUnlock: () {},
        builder: (_) => MaterialApp.router(routerConfig: router),
      ),
    );
    router.push<void>('/detail');
    await tester.pumpAndSettle();
    expect(find.text('First view transaction'), findsOneWidget);

    await tester.runAsync(() async {
      final opened = inventory.openedViews;
      if (opened == null) fail('fixture did not open');
      expect(await opened.activate(second.id, session: old), isA<Ok>());
    });
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(session.isCurrent(old), isFalse);
    expect(disposed, isTrue);
    expect(find.text('First view transaction'), findsNothing);
    expect(find.text('Home ${second.id.value}'), findsNothing);
    expect(retirements, 1);
    expect(notifications.visible, isNotEmpty);

    done.complete();
    await tester.pumpAndSettle();
    expect(find.text('Home ${second.id.value}'), findsOneWidget);
    expect(router.canPop(), isFalse);
    await tester.runAsync(notifications.expectWithdrawn);

    done = Completer<void>();
    await tester.runAsync(() => inventory.lock());
    await tester.pumpAndSettle();
    expect(find.text('Home ${second.id.value}'), findsNothing);
    expect(find.text('Unlock'), findsNothing);
    expect(retirements, 2);
    done.complete();
    await tester.pumpAndSettle();
    expect(find.text('Unlock'), findsOneWidget);
    expect(router.canPop(), isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(notifications.store.close);
  });
  for (final failingHook in ['notifications', 'silent']) {
    testWidgets(
      'session waits for the production hooks when $failingHook fails',
      (tester) async {
        final fixture = await _openInventory(tester);
        var engines = Completer<void>();
        final silent = Completer<Result<void, Failure>>();
        final notifications = Completer<Result<void, Failure>>();
        final hooks = <String>[];
        var replaced = false;
        var recover = false;
        await tester.pumpWidget(
          SessionTransition(
            session: fixture.inventory.foregroundSession,
            endSession: () => retireSessionHooks(
              stopEngines: () {
                hooks.add('engines');
                return engines.future;
              },
              closeSilent: () {
                hooks.add('silent');
                return recover ? Future.value(const Ok(null)) : silent.future;
              },
              withdrawNotifications: () {
                hooks.add('notifications');
                return recover
                    ? Future.value(const Ok(null))
                    : notifications.future;
              },
            ),
            replace: (_) => replaced = true,
            onUnlock: () {},
            builder: (_) => Text(
              replaced ? 'Replacement' : 'Previous wallet',
              textDirection: TextDirection.ltr,
            ),
          ),
        );
        await tester.runAsync(() => fixture.inventory.lock());
        await tester.pumpAndSettle();
        expect(hooks, unorderedEquals(['engines', 'silent', 'notifications']));
        expect(find.text('Previous wallet'), findsNothing);
        silent.complete(
          failingHook == 'silent'
              ? const Err(SilentSessionBusy())
              : const Ok(null),
        );
        await tester.pump();
        expect(replaced, isFalse);
        notifications.complete(
          failingHook == 'notifications'
              ? const Err(NotificationsStoreUnavailableFailure())
              : const Ok(null),
        );
        await tester.pump();
        expect(replaced, isFalse);
        engines.complete();
        await tester.pump();
        expect(replaced, isFalse);
        await tester.pump(const Duration(milliseconds: 249));
        expect(hooks.where((hook) => hook == failingHook), hasLength(1));
        await tester.pump(const Duration(milliseconds: 1));
        expect(hooks.where((hook) => hook == failingHook), hasLength(2));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
        expect(hooks.where((hook) => hook == failingHook), hasLength(3));
        expect(find.text('Oops! Something went wrong'), findsOneWidget);
        expect(find.text('Replacement'), findsNothing);
        recover = true;
        engines = Completer<void>();
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(find.text('Replacement'), findsNothing);
        engines.complete();
        await tester.pumpAndSettle();
        expect(find.text('Replacement'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'a later unconfirmed engine stop takes priority over withdrawal failure',
    (tester) async {
      final fixture = await _openInventory(tester);
      final stopped = Completer<void>();
      final silentClosed = Completer<Result<void, Failure>>();
      var withdrawalAttempts = 0;
      var stopCalls = 0;
      final engines = SessionEngines([
        SessionEngine(
          name: 'failing engine',
          suspend: () {
            stopCalls++;
            return stopped.future;
          },
          resume: () => fail('Unconfirmed engine must not resume'),
        ),
        SessionEngine(
          name: 'healthy engine',
          suspend: () async {},
          resume: () => fail('Session must not resume'),
        ),
      ]);
      final startup = ForegroundWalletStartup(
        initialize: () async => const Ok(null),
        startWatchers: () {},
        engines: engines,
      );
      await startup.start();
      addTearDown(startup.dispose);
      var replacements = 0;
      await tester.pumpWidget(
        SessionTransition(
          readLocale: () async => const Locale('fr'),
          session: fixture.inventory.foregroundSession,
          endSession: () {
            startup.onLockChanged(true);
            return retireSessionHooks(
              stopEngines: startup.waitForSessionEngines,
              closeSilent: () => silentClosed.future,
              withdrawNotifications: () async {
                withdrawalAttempts++;
                return const Err(NotificationsStoreUnavailableFailure());
              },
            );
          },
          replace: (_) => replacements++,
          onUnlock: () {},
          builder: (_) =>
              const Text('Wallet', textDirection: TextDirection.ltr),
        ),
      );

      await tester.runAsync(() => fixture.inventory.lock());
      await tester.pumpAndSettle();
      expect(find.text('Wallet'), findsNothing);
      expect(replacements, 0);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 500));
      expect(withdrawalAttempts, 3);
      expect(find.byType(SessionRetirementErrorScreen), findsNothing);

      stopped.completeError(Exception('private engine failure'));
      await tester.pumpAndSettle();
      expect(find.byType(SessionRetirementErrorScreen), findsNothing);

      silentClosed.complete(const Ok(null));
      await tester.pumpAndSettle();
      expect(replacements, 0);
      expect(find.byType(SessionRetirementErrorScreen), findsOneWidget);
      expect(find.textContaining('private engine failure'), findsNothing);

      expect(find.text('Retry'), findsNothing);
      expect(find.text('Fermez et rouvrez l’application.'), findsOneWidget);
      expect(stopCalls, 1);
      expect(replacements, 0);
      expect(find.byType(SessionRetirementErrorScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('failed retirement offers retry without restoring the old view', (
    tester,
  ) async {
    final fixture = await _openInventory(tester);
    final session = fixture.inventory.foregroundSession;
    var attempts = 0;
    var replaced = false;
    final retry = Completer<void>();
    await tester.pumpWidget(
      SessionTransition(
        session: session,
        endSession: () {
          if (attempts++ == 0) throw StateError('private failure details');
          return retry.future;
        },
        replace: (_) => replaced = true,
        onUnlock: () {},
        builder: (_) => Text(
          replaced ? 'Replacement' : 'Previous wallet',
          textDirection: TextDirection.ltr,
        ),
      ),
    );

    await tester.runAsync(() => fixture.inventory.lock());
    await tester.pumpAndSettle();
    expect(find.text('Previous wallet'), findsNothing);
    expect(find.text('Replacement'), findsNothing);
    expect(find.textContaining('private failure details'), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('Replacement'), findsNothing);
    retry.complete();
    await tester.pumpAndSettle();
    expect(find.text('Replacement'), findsOneWidget);
  });
}

final class _Detail extends StatefulWidget {
  final VoidCallback onDispose;

  const _Detail({required this.onDispose});

  @override
  State<_Detail> createState() => _DetailState();
}

final class _DetailState extends State<_Detail> {
  @override
  Widget build(BuildContext context) => const Text('First view transaction');

  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }
}
