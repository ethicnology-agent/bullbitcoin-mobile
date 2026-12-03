import 'package:bb_mobile/backup_return.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

void main() {
  late BackupReturn backupReturn;
  late bool returned;
  late bool completed;

  setUp(() {
    backupReturn = BackupReturn();
    returned = false;
    completed = false;
  });

  /// The backup test: two screens, the last one reporting success.
  Future<void> openFlow(BuildContext context) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (context) => TextButton(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => TextButton(
              onPressed: () => returned = backupReturn.returnToOrigin(),
              child: const Text('Got it'),
            ),
          ),
        ),
        child: const Text('Start test'),
      ),
    ),
  );

  testWidgets('a successful test returns to the flow that opened it', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              await backupReturn.open(context, openFlow);
              completed = true;
            },
            child: const Text('Creating Everyday'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Creating Everyday'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start test'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    expect(returned, isTrue);
    expect(completed, isTrue);
    expect(find.text('Creating Everyday'), findsOneWidget);
    expect(backupReturn.returnToOrigin(), isFalse);
  });

  testWidgets('clearing the return revokes an in-flight backup', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => backupReturn.open(context, openFlow),
            child: const Text('Create view'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Create view'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start test'));
    await tester.pumpAndSettle();
    backupReturn.clear();
    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    expect(returned, isFalse);
    expect(find.text('Got it'), findsOneWidget);
  });

  testWidgets('without a waiting flow, success is left to the host', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => openFlow(context),
            child: const Text('Settings'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start test'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    expect(returned, isFalse);
    expect(find.text('Got it'), findsOneWidget);
  });

  testWidgets('as in the app: GoRouter status page over an imperative '
      'creation route, success reported from a nested navigator', (
    tester,
  ) async {
    final name = TextEditingController();
    addTearDown(name.dispose);
    var wentHome = false;
    late final GoRouter router;
    router = GoRouter(
      initialLocation: '/views',
      routes: [
        GoRoute(path: '/', builder: (_, _) => const Text('home')),
        GoRoute(
          path: '/views',
          builder: (context, _) => TextButton(
            // Mirage pushes the creation flow imperatively.
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (context) => Scaffold(
                  body: Column(
                    children: [
                      TextField(controller: name),
                      TextButton(
                        onPressed: () async {
                          await backupReturn.open(
                            context,
                            (context) => context.push<void>('/backup'),
                          );
                          completed = true;
                        },
                        child: const Text('Test your backups'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            child: const Text('Create view'),
          ),
        ),
        GoRoute(
          path: '/backup',
          // The backup test runs in its own navigator, as the physical flow.
          builder: (_, _) => Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (context) => TextButton(
                      onPressed: () {
                        // The host's success handler.
                        returned = backupReturn.returnToOrigin();
                        if (!returned) {
                          wentHome = true;
                          router.go('/');
                        }
                      },
                      child: const Text('Got it'),
                    ),
                  ),
                ),
                child: const Text('Start test'),
              ),
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.tap(find.text('Create view'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Everyday');
    await tester.tap(find.text('Test your backups'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start test'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    expect(returned, isTrue);
    expect(wentHome, isFalse);
    expect(completed, isTrue);
    expect(find.text('Test your backups'), findsOneWidget);
    expect(find.text('Everyday'), findsOneWidget);
    expect(router.state.uri.path, '/views');
  });
}
