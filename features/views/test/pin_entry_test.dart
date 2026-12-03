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
  late List<String> submitted;

  setUp(() {
    submitted = [];
    ScreenCaptureProtection.instance.enabledByUser = true;
  });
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
          onSubmit: submitted.add,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String digits) async {
    for (final digit in digits.split('')) {
      await tester.tap(
        find.descendant(
          of: find.byType(BullPinPad),
          matching: find.text(digit),
        ),
      );
      await tester.pump();
    }
  }

  BullButton continueButton(WidgetTester tester) =>
      tester.widget<BullButton>(find.widgetWithText(BullButton, 'Continue'));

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
    await type(tester, '471953');
    await tester.tap(find.byTooltip('Show PIN'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('471953')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });

  testWidgets('with Screen Privacy turned off by the user the pad shows '
      'without blocking capture, as the access PIN screens do', (tester) async {
    ScreenCaptureProtection.instance.enabledByUser = false;
    addTearDown(() => ScreenCaptureProtection.instance.enabledByUser = true);
    final methods = <String>[];
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      call,
    ) async {
      methods.add(call.method);
      return true;
    });
    await tester.pumpWidget(
      _app(
        PinEntryScreen(
          title: 'Choose PIN',
          prompt: 'Choose the PIN of every view',
          button: 'Continue',
          onBack: () {},
          onSubmit: submitted.add,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(BullPinPad), findsOneWidget);
    expect(methods, isNot(contains('screenshotOff')));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a new PIN takes six to eight digits, as the hint says', (
    tester,
  ) async {
    await pump(tester, protects: true);
    expect(find.text('6 to 8 digits'), findsOneWidget);
    await type(tester, '47195');
    expect(continueButton(tester).disabled, isTrue);
    await type(tester, '3');
    expect(continueButton(tester).disabled, isFalse);
    await type(tester, '2864');
    await tester.tap(find.widgetWithText(BullButton, 'Continue'));
    await tester.pump();
    expect(submitted, ['47195328']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
