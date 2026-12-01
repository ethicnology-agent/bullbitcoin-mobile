import 'package:bull_ui/app_theme.dart';
import 'package:bull_ui/bull_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:secrets/storage.dart' show multiViewSupported;
import 'package:views/setup.dart';
import 'package:views/views.dart';

import 'support/fake_views_port.dart';

/// Mounts the feature as the shell does, with the build's own gate, and
/// navigates to Mirage. Runs in both builds: the ordinary one and the one
/// compiled with `--dart-define=BULL_MULTI_VIEW=true`.
void main() {
  Future<GoRouter> navigate(
    WidgetTester tester, {
    required bool superuser,
    required bool devMode,
  }) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final feature = ViewsFeature.forPort(
      FakeViewsPort(),
      enabled: multiViewSupported,
      readRouteAccess: (_) =>
          (isSuperuser: superuser, isDevModeEnabled: devMode),
      gateClosedRedirectPath: '/home',
    );
    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(path: '/home', builder: (_, _) => const Text('home')),
        ...feature.routes,
      ],
      errorBuilder: (_, _) => const Text('no route'),
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: AppTheme.themeData(AppThemeType.light),
        localizationsDelegates: const [
          bullUiLocalizationsDelegate,
          ViewsLocalizations.delegate,
        ],
        supportedLocales: ViewsLocalizations.supportedLocales,
        routerConfig: router,
      ),
    );
    router.go(ViewsRouteData.path);
    await tester.pumpAndSettle();
    return router;
  }

  testWidgets('a build without views has no Mirage route', (tester) async {
    await navigate(tester, superuser: true, devMode: true);
    expect(find.text('no route'), findsOneWidget);
  }, skip: multiViewSupported);

  group('a build with views', () {
    for (final (superuser, devMode) in [(false, true), (true, false)]) {
      testWidgets('sends superuser $superuser, developer mode $devMode home', (
        tester,
      ) async {
        final router = await navigate(
          tester,
          superuser: superuser,
          devMode: devMode,
        );
        expect(router.state.uri.path, '/home');
        expect(find.text('Mirage'), findsNothing);
      });
    }

    testWidgets('opens Mirage to a superuser in developer mode', (
      tester,
    ) async {
      final router = await navigate(tester, superuser: true, devMode: true);
      expect(router.state.uri.path, ViewsRouteData.path);
      expect(find.text('Mirage'), findsOneWidget);
    });
  }, skip: !multiViewSupported);
}
