import 'package:bull_ui/app_theme.dart';
import 'package:bull_ui/bull_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:screen_privacy/screen_privacy.dart';
import 'package:views/src/ui/pin_entry.dart';
import 'package:views/views.dart';

const _channel = MethodChannel('com.flutterplaza.no_screenshot_methods');

Widget _app(Widget child) => MaterialApp(
  theme: AppTheme.themeData(AppThemeType.light),
  localizationsDelegates: const [
    bullUiLocalizationsDelegate,
    ViewsLocalizations.delegate,
  ],
  supportedLocales: ViewsLocalizations.supportedLocales,
  home: child,
);

void main() {
  setUp(() => ScreenCaptureProtection.instance.enabledByUser = true);
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null),
  );

  Future<void> pump(WidgetTester tester, {required bool protects}) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async => call.method == 'screenshotOff' ? protects : true,
    );
    await tester.pumpWidget(
      _app(
        PinEntryScreen(
          title: 'Choose PIN',
          prompt: 'Choose the PIN of every view',
          button: 'Continue',
          onBack: () {},
          onSubmit: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('no PIN pad until screen capture is blocked', (tester) async {
    await pump(tester, protects: false);
    expect(find.byType(BullPinPad), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('with capture blocked, typed digits stay out of the semantics', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pump(tester, protects: true);
    expect(find.byType(BullPinPad), findsOneWidget);
    for (final digit in ['4', '7', '1', '9']) {
      await tester.tap(
        find.descendant(
          of: find.byType(BullPinPad),
          matching: find.text(digit),
        ),
      );
      await tester.pump();
    }
    await tester.tap(find.byTooltip('Show PIN'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('4719')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });
}
