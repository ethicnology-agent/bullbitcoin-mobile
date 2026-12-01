import 'dart:async';

import 'package:bull_ui/app_theme.dart';
import 'package:bull_ui/bull_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:secrets/storage.dart' show ViewId, ViewSummary;
import 'package:views/src/domain/views_failure.dart';
import 'package:views/src/presentation/views_cubit.dart';
import 'package:views/src/ui/view_switcher.dart';
import 'package:views/src/views_feature.dart' show viewsCubit;
import 'package:views/views.dart';

import 'support/fake_views_port.dart';

ViewSummary _view(String id, String name) => ViewSummary(
  id: ViewId(id),
  name: name,
  isProtected: true,
  backgroundEnabled: false,
);

void main() {
  late FakeViewsPort port;
  late ViewsCubit cubit;

  setUp(() {
    port = FakeViewsPort(protected: true)
      ..views = [_view('all', 'All wallets'), _view('cold', 'Cold storage')];
  });

  /// Home, then a page holding the switcher on top of it, as the shell
  /// stacks routes.
  Future<void> pumpSwitcher(WidgetTester tester, {double scale = 1}) async {
    cubit = viewsCubit(port, loadWallets: false);
    addTearDown(cubit.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.themeData(AppThemeType.light),
        localizationsDelegates: const [
          bullUiLocalizationsDelegate,
          ViewsLocalizations.delegate,
        ],
        supportedLocales: ViewsLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child ?? const SizedBox.shrink(),
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => Scaffold(
                      body: Column(
                        children: [
                          const Text('Wallet home'),
                          BlocProvider.value(
                            value: cubit,
                            child: const ViewSwitcher(),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                child: const Text('Open home'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open home'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Switch view'));
    await tester.pumpAndSettle();
  }

  Finder sheetTitle() => find.descendant(
    of: find.byType(BottomSheet),
    matching: find.text('Switch view'),
  );

  testWidgets('a refused switch keeps the sheet open and says why', (
    tester,
  ) async {
    await pumpSwitcher(tester);
    port.refuseNext = const ViewsUnavailableFailure();
    await tester.tap(find.text('Cold storage'));
    await tester.pumpAndSettle();
    expect(port.calls, ['activate:cold']);
    expect(sheetTitle(), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(BullAlertCard),
      ),
      findsOneWidget,
    );
    expect(find.text('Wallet home'), findsOneWidget);
  });

  testWidgets('a pending switch ignores a second tap, then closes the sheet', (
    tester,
  ) async {
    await pumpSwitcher(tester);
    final hold = port.holdActivation = Completer<void>();
    await tester.tap(find.text('Cold storage'));
    await tester.pump();
    await tester.tap(find.text('Cold storage'));
    await tester.pump();
    expect(port.calls, ['activate:cold']);
    expect(sheetTitle(), findsOneWidget);
    hold.complete();
    await tester.pumpAndSettle();
    expect(sheetTitle(), findsNothing);
    expect(find.text('Wallet home'), findsOneWidget);
  });

  testWidgets('a switch finishing after the sheet was dismissed pops nothing', (
    tester,
  ) async {
    await pumpSwitcher(tester);
    final hold = port.holdActivation = Completer<void>();
    await tester.tap(find.text('Cold storage'));
    await tester.pump();
    Navigator.of(tester.element(sheetTitle())).pop();
    await tester.pumpAndSettle();
    expect(sheetTitle(), findsNothing);
    hold.complete();
    await tester.pumpAndSettle();
    expect(find.text('Wallet home'), findsOneWidget);
  });

  testWidgets('every view stays reachable in landscape with large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(2532, 1170);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    port.views = [for (var i = 0; i < 12; i++) _view('v$i', 'View $i')];
    port.active = const ViewId('v0');
    await pumpSwitcher(tester, scale: 2);
    expect(tester.takeException(), isNull);
    final last = find.text('View 11');
    await tester.scrollUntilVisible(
      last,
      100,
      scrollable: find
          .descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(port.calls, ['activate:v11']);
    expect(tester.takeException(), isNull);
  });
}
