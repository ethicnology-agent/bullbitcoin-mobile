import 'dart:async';
import 'dart:io';

import 'package:bb_mobile/session_transition.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';

import 'support/inventory_fixture.dart';

void main() {
  testWidgets('switch retires the detail before showing the new home; lock '
      'runs the same hooks', (tester) async {
    late InventoryFixture fixture;
    late ViewSummary second;
    await tester.runAsync(() async {
      FakeSecureStoragePlatform().install();
      final directory = await Directory.systemTemp.createTemp(
        'session-transition-',
      );
      addTearDown(() => directory.delete(recursive: true));
      fixture = await InventoryFixture.open(directory);
      addTearDown(fixture.close);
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
    final hooks = <String>[];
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
          hooks.addAll(['silent', 'notifications', 'engines']);
          await done.future;
        },
        replace: (locked) {
          expect(disposed, isTrue);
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
      expect(await opened.activate(second.id), isA<Ok>());
    });
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(session.isCurrent(old), isFalse);
    expect(disposed, isTrue);
    expect(find.text('First view transaction'), findsNothing);
    expect(find.text('Home ${second.id.value}'), findsNothing);
    expect(hooks, ['silent', 'notifications', 'engines']);

    done.complete();
    await tester.pumpAndSettle();
    expect(find.text('Home ${second.id.value}'), findsOneWidget);
    expect(router.canPop(), isFalse);

    done = Completer<void>();
    await tester.runAsync(() => inventory.lock());
    await tester.pumpAndSettle();
    expect(find.text('Home ${second.id.value}'), findsNothing);
    expect(find.text('Unlock'), findsNothing);
    expect(hooks, [
      'silent',
      'notifications',
      'engines',
      'silent',
      'notifications',
      'engines',
    ]);
    done.complete();
    await tester.pumpAndSettle();
    expect(find.text('Unlock'), findsOneWidget);
    expect(router.canPop(), isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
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
