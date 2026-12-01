import 'dart:io';

import 'package:bb_mobile/localizations.dart';
import 'package:bb_mobile/overview_router.dart';
import 'package:bull_ui/app_theme.dart';
import 'package:bull_ui/bull_ui.dart' show bullUiLocalizationsDelegate;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show multiViewSupported;
import 'package:secrets/testing.dart';
import 'package:views/setup.dart' show ViewsFeature;

import '../../../../support/inventory_fixture.dart';

/// The home header's title row, as the shell composes it. Runs in both
/// builds: the ordinary one and the one compiled with
/// `--dart-define=BULL_MULTI_VIEW=true` (`make secrets-multiview-test`).
void main() {
  late Directory directory;
  late InventoryFixture fixture;
  late ViewsFeature views;

  setUp(() async {
    FakeSecureStoragePlatform().install();
    directory = await Directory.systemTemp.createTemp('home-switcher-');
    fixture = await InventoryFixture.open(directory);
    views = ViewsFeature.mount(
      inventory: fixture.inventory,
      enabled: multiViewSupported,
      readRouteAccess: (_) => (isSuperuser: true, isDevModeEnabled: true),
      gateClosedRedirectPath: '/',
      onBackUp: (_) async {},
    );
  });

  tearDown(() async {
    await fixture.close();
    await directory.delete(recursive: true);
  });

  Future<void> pumpTitle(WidgetTester tester, Key key) async {
    await tester.pumpWidget(
      MaterialApp(
        key: key,
        theme: AppTheme.themeData(AppThemeType.light),
        localizationsDelegates: const [
          bullUiLocalizationsDelegate,
          ...appLocalizationsDelegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) =>
                OverviewRouter.homeTitle(
                  views,
                  color: context.appColors.onPrimary,
                ) ??
                const Text('no title'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a build without views adds no title to the header', (
    tester,
  ) async {
    expect(OverviewRouter.homeTitle(views, color: Colors.white), isNull);
    await pumpTitle(tester, const ValueKey('release'));
    expect(find.text('no title'), findsOneWidget);
  }, skip: multiViewSupported);

  testWidgets('the switcher appears only once two views are open', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpTitle(tester, const ValueKey('one view'));
    expect(find.text('no title'), findsNothing);
    expect(find.bySemanticsLabel('Switch view'), findsNothing);

    final opened =
        fixture.inventory.openedViews ?? fail('Expected an open inventory');
    final inUse = opened.views.single.name;
    final created = await tester.runAsync(
      () => opened.administration.create(name: 'Other'),
    );
    expect(created, isA<Ok>());

    await pumpTitle(tester, const ValueKey('two views'));
    expect(
      tester.getSemantics(find.bySemanticsLabel('Switch view')),
      matchesSemantics(
        label: 'Switch view',
        value: inUse,
        isButton: true,
        hasTapAction: true,
      ),
    );
    final label = find.text(inUse);
    expect(
      tester.widget<Text>(label).style?.color,
      tester.element(label).appColors.onPrimary,
    );
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    semantics.dispose();
  }, skip: !multiViewSupported);
}
