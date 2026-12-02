import 'package:bull_ui/app_theme.dart';
import 'package:bull_ui/bull_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:screen_privacy/screen_privacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:secrets/storage.dart' show ViewId, ViewSummary;
import 'package:views/setup.dart';
import 'package:views/src/domain/entities/linked_account.dart';
import 'package:views/src/domain/views_failure.dart';
import 'package:views/src/presentation/views_cubit.dart';
import 'package:views/src/ui/backup_check_screen.dart';
import 'package:views/src/ui/view_switcher.dart';
import 'package:views/src/ui/views_host.dart';
import 'package:views/src/views_feature.dart' show mirageScreen, viewsCubit;
import 'package:views/views.dart';

import 'support/fake_views_port.dart';

Widget _app(Widget child) => MaterialApp(
  theme: AppTheme.themeData(AppThemeType.light),
  localizationsDelegates: const [
    bullUiLocalizationsDelegate,
    ViewsLocalizations.delegate,
  ],
  supportedLocales: ViewsLocalizations.supportedLocales,
  home: child,
);

const _secondView = ViewSummary(
  id: ViewId('cold'),
  name: 'Cold storage',
  isProtected: true,
  backgroundEnabled: false,
);

ViewsRouteAccess _open(BuildContext _) =>
    (isSuperuser: true, isDevModeEnabled: true);

void main() {
  late FakeViewsPort port;
  late ViewsCubit cubit;
  late int backups;

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
  }

  Future<void> pumpMirage(
    WidgetTester tester, {
    List<LinkedAccount> linked = const [],
    Future<void> Function(BuildContext context)? onBackUp,
  }) async {
    phone(tester);
    cubit = viewsCubit(port, linkedSources: seedSources(linked));
    addTearDown(cubit.close);
    await tester.pumpWidget(
      _app(
        BlocProvider.value(
          value: cubit,
          child: mirageScreen(
            port,
            host: ViewsHost(
              onBackUp: onBackUp ?? (_) async => backups++,
              walletTrailing: (context, id) => Text('balance-$id'),
            ),
            onBack: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> typePin(WidgetTester tester, String pin, String button) async {
    for (final digit in pin.split('')) {
      await tester.tap(
        find.descendant(
          of: find.byType(BullPinPad),
          matching: find.text(digit),
        ),
      );
      await tester.pump();
    }
    await tester.tap(find.widgetWithText(BullButton, button));
    await tester.pumpAndSettle();
  }

  Future<void> tapText(WidgetTester tester, String text) async {
    await tester.scrollUntilVisible(
      find.text(text),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  void expectNoPinInState(List<String> pins) {
    for (final pin in pins) {
      expect(cubit.state.toString(), isNot(contains(pin)));
    }
  }

  setUp(() {
    port = FakeViewsPort();
    backups = 0;
    // The PIN screens draw their pad once screen capture is blocked.
    ScreenCaptureProtection.instance.enabledByUser = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.flutterplaza.no_screenshot_methods'),
          (_) async => true,
        );
  });

  testWidgets('Mirage lists the view in use and its wallets grouped per seed, '
      'each with the host balance', (tester) async {
    await pumpMirage(tester);
    expect(find.text('Your view'), findsOneWidget);
    expect(find.text('All wallets'), findsOneWidget);
    expect(find.text('Seed a3f2 91c0'), findsOneWidget);
    expect(find.text('Seed 7be0 44d1'), findsOneWidget);
    expect(find.text('Watch-only wallet'), findsOneWidget);
    expect(find.text('balance-w1'), findsOneWidget);
    expect(find.text('Create view'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Off while views are protected'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('Shared by every view'), findsNothing);
  });

  testWidgets('a Silent Payments account sits under its seed and is selected '
      'with it', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpMirage(
      tester,
      linked: [
        LinkedAccount(parent: seedA, kind: LinkedAccountKind.silentPayments),
        LinkedAccount(parent: seedB, kind: LinkedAccountKind.ark),
      ],
    );
    expect(find.text('Silent Payments'), findsOneWidget);
    await tapText(tester, 'Silent Payments');
    expect(find.text('2 wallets · 1 seed'), findsOneWidget);
    expect(
      tester.getSemantics(
        find.bySemanticsLabel(RegExp('^Silent Payments. Goes with its seed')),
      ),
      isSemantics(hasCheckedState: true, isChecked: true, hasTapAction: true),
    );
    expect(
      find.text(
        'Goes with its seed. Shared by every view, turned off once views have '
        'a PIN.',
      ),
      findsNWidgets(2),
    );
    await tapText(tester, 'Ark');
    expect(find.text('3 wallets · 2 seeds'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('selecting a wallet selects every wallet of its seed and the '
      'summary counts wallets and seeds', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpMirage(tester);
    await tester.tap(find.text('Secure Bitcoin'));
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(
        find.bySemanticsLabel(
          'Instant Payments, with 1 other wallet from the same seed',
        ),
      ),
      matchesSemantics(
        label: 'Instant Payments, with 1 other wallet from the same seed',
        isButton: true,
        hasCheckedState: true,
        isChecked: true,
        hasTapAction: true,
      ),
    );
    await tapText(tester, 'Coldcard Q');
    expect(find.text('3 wallets · 1 seed'), findsOneWidget);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    semantics.dispose();
  });

  testWidgets('turning the first PIN on creates the view with its wallets '
      'and one PIN for every view; the PIN stays out of the cubit', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpMirage(tester);
    await tester.tap(find.text('Secure Bitcoin'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create view'));
    await tester.pumpAndSettle();
    expect(find.text('2 wallets · 1 seed'), findsOneWidget);
    expect(find.text('Using Mirage as a decoy?'), findsNothing);
    await tester.enterText(find.byType(TextField), 'Everyday');
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(
      find.text('One PIN for every view, All wallets included.'),
      findsOneWidget,
    );
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await tester.tap(find.widgetWithText(BullButton, 'Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Choose the PIN of every view'), findsOneWidget);
    await typePin(tester, '2580', 'Continue');
    await typePin(tester, '2580', 'Confirm');
    expect(port.calls.last, 'create:Everyday:${seedA.hex}::everyView(2580):-');
    expect(find.text('Everyday is ready'), findsOneWidget);
    expectNoPinInState(['2580']);
    semantics.dispose();
  });

  testWidgets('the whole "Protect with a PIN" row is one toggle', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpMirage(tester);
    await tester.tap(find.text('Secure Bitcoin'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create view'));
    await tester.pumpAndSettle();
    final row = find.bySemanticsLabel('Protect with a PIN');
    expect(
      tester.getSemantics(row),
      isSemantics(
        label: 'Protect with a PIN',
        hasToggledState: true,
        isToggled: false,
        hasTapAction: true,
      ),
    );
    await tester.tap(find.text('Protect with a PIN'));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    expect(
      tester.getSemantics(row),
      isSemantics(
        label: 'Protect with a PIN',
        hasToggledState: true,
        isToggled: true,
        hasTapAction: true,
      ),
    );
    semantics.dispose();
  });

  testWidgets('a different PIN shows the decoy tip and asks the current PIN '
      'first once views have a PIN', (tester) async {
    port = FakeViewsPort(protected: true);
    await pumpMirage(tester);
    await tapText(tester, 'Coldcard Q');
    await tester.tap(find.text('Create view'));
    await tester.pumpAndSettle();
    expect(find.byType(Switch), findsNothing);
    await tester.enterText(find.byType(TextField), 'Decoy');
    await tester.tap(find.text('Use a different PIN'));
    await tester.pumpAndSettle();
    expect(find.text('Using Mirage as a decoy?'), findsOneWidget);
    await tester.tap(find.widgetWithText(BullButton, 'Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Enter the PIN of the view in use'), findsOneWidget);
    await typePin(tester, '1111', 'Continue');
    port.refuseNext = const ViewsPinRefusedFailure();
    await typePin(tester, '2222', 'Continue');
    await typePin(tester, '2222', 'Confirm');
    expect(port.calls.last, 'create:Decoy::w4:own(2222):1111');
    expect(
      find.text('This PIN was not accepted. Try again later.'),
      findsOneWidget,
    );
    expect(find.textContaining('attempt'), findsNothing);
    expectNoPinInState(['1111', '2222']);
  });

  testWidgets('an untested seed is listed alone and the host test flow is '
      'opened from it; cancelling writes nothing', (tester) async {
    port.unbacked = [seedB];
    await pumpMirage(tester);
    await tester.tap(find.text('Savings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create view'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Savings');
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(BullButton, 'Continue'));
    await tester.pumpAndSettle();
    expect(find.byType(BackupCheckScreen), findsOneWidget);
    expect(find.text('Seed 7be0 44d1'), findsOneWidget);
    expect(find.text('Seed a3f2 91c0'), findsNothing);
    port.unbacked = const [];
    await tester.tap(find.widgetWithText(BullButton, 'Test your backups'));
    await tester.pumpAndSettle();
    expect(backups, 1);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Your view'), findsOneWidget);
    expect(port.calls.where((call) => call.startsWith('create')), isEmpty);
  });

  testWidgets('the backup check offers one action for every listed seed, '
      'since the host flow cannot target a seed', (tester) async {
    port.unbacked = [seedA, seedB];
    await pumpMirage(tester);
    await tester.tap(find.text('Secure Bitcoin'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create view'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Everyday');
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(BullButton, 'Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Seed a3f2 91c0'), findsOneWidget);
    expect(find.text('Seed 7be0 44d1'), findsOneWidget);
    expect(
      find.widgetWithText(BullButton, 'Test your backups'),
      findsOneWidget,
    );
    expect(find.text('Test backup'), findsNothing);
    port.unbacked = const [];
    await tester.tap(find.widgetWithText(BullButton, 'Test your backups'));
    await tester.pumpAndSettle();
    expect(backups, 1);
    expect(find.text('Seed a3f2 91c0'), findsNothing);
  });

  testWidgets('the backup test returns to the backup check with the creation '
      'kept', (tester) async {
    port.unbacked = [seedA];
    await pumpMirage(
      tester,
      onBackUp: (context) async {
        backups++;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Got it'),
              ),
            ),
          ),
        );
      },
    );
    await tester.tap(find.text('Secure Bitcoin'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create view'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Everyday');
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(BullButton, 'Continue'));
    await tester.pumpAndSettle();
    port.unbacked = const [];
    await tester.tap(find.widgetWithText(BullButton, 'Test your backups'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    expect(backups, 1);
    expect(find.byType(BackupCheckScreen), findsOneWidget);
    await tester.tap(find.widgetWithText(BullButton, 'Continue'));
    await tester.pumpAndSettle();
    await typePin(tester, '2580', 'Continue');
    await typePin(tester, '2580', 'Confirm');
    expect(port.calls.last, 'create:Everyday:${seedA.hex}::everyView(2580):-');
  });

  testWidgets('the detail of a view: use it, a different PIN after the '
      'current one, and the delete refusal', (tester) async {
    port = FakeViewsPort(protected: true)
      ..views = [FakeViewsPort(protected: true).views.single, _secondView];
    final semantics = tester.ensureSemantics();
    await pumpMirage(tester);
    expect(find.text('Your views'), findsOneWidget);
    await tester.tap(find.text('Cold storage'));
    await tester.pumpAndSettle();
    expect(find.text('Use this view'), findsOneWidget);
    expect(find.text('Use this view to see its wallets.'), findsOneWidget);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await tester.tap(find.text('Use a different PIN'));
    await tester.pumpAndSettle();
    await typePin(tester, '1111', 'Continue');
    await typePin(tester, '3333', 'Continue');
    await typePin(tester, '3333', 'Confirm');
    expect(port.calls.last, 'setPin:cold:3333:1111');
    expectNoPinInState(['1111', '3333']);
    await tester.tap(find.widgetWithText(BullButton, 'Done'));
    await tester.pumpAndSettle();
    port.refuseNext = const ViewsHoldsSecretsFailure();
    await tester.tap(find.text('Delete this view'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(BullButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'This view holds a seed no other view holds. Move it to another '
        'view first.',
      ),
      findsOneWidget,
    );
    semantics.dispose();
  });

  testWidgets('the background switch of the view in use carries its warning', (
    tester,
  ) async {
    await pumpMirage(tester);
    await tester.tap(find.text('All wallets'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Public wallet data only. Its notifications can appear on the lock '
        'screen.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(port.calls.last, 'background:false');
  });

  testWidgets('a different PIN restarts at the current PIN when refused and '
      'confirms that the view stays open until the app locks', (tester) async {
    port = FakeViewsPort(protected: true)
      ..views = [FakeViewsPort(protected: true).views.single, _secondView];
    await pumpMirage(tester);
    await tester.tap(find.text('Cold storage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use a different PIN'));
    await tester.pumpAndSettle();
    await typePin(tester, '9999', 'Continue');
    port.refuseNext = const ViewsPinRefusedFailure();
    await typePin(tester, '3333', 'Continue');
    await typePin(tester, '3333', 'Confirm');
    expect(find.text('Enter the PIN of the view in use'), findsOneWidget);
    expect(
      find.text('This PIN was not accepted. Try again later.'),
      findsOneWidget,
    );
    await typePin(tester, '1111', 'Continue');
    await typePin(tester, '3333', 'Continue');
    await typePin(tester, '3333', 'Confirm');
    expect(port.calls.last, 'setPin:cold:3333:1111');
    expect(
      find.text(
        'Cold storage stays open until you lock the app. Then enter its new '
        'PIN to open it.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(BullButton, 'Done'));
    await tester.pumpAndSettle();
    expect(find.text('Use this view'), findsOneWidget);
    expect(
      find.text('This PIN was not accepted. Try again later.'),
      findsNothing,
    );
  });

  testWidgets('a refusal shown in a detail is gone when the detail opens '
      'again', (tester) async {
    port = FakeViewsPort()..views = [FakeViewsPort().views.single, _secondView];
    await pumpMirage(tester);
    await tester.tap(find.text('All wallets'));
    await tester.pumpAndSettle();
    port.refuseNext = const ViewsUnexpectedFailure();
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(find.text('Something went wrong.'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Something went wrong.'), findsNothing);
    await tester.tap(find.text('All wallets'));
    await tester.pumpAndSettle();
    expect(find.text('Something went wrong.'), findsNothing);
  });

  testWidgets('the view in use offers no deletion', (tester) async {
    port = FakeViewsPort()..views = [FakeViewsPort().views.single, _secondView];
    await pumpMirage(tester);
    await tester.tap(find.text('All wallets'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this view'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cold storage'));
    await tester.pumpAndSettle();
    await tapText(tester, 'Delete this view');
    expect(find.text('Delete'), findsOneWidget);
  });

  testWidgets('the switcher is silent with one view and names the view in '
      'use with two', (tester) async {
    final one = viewsCubit(port, loadWallets: false);
    addTearDown(one.close);
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: BlocProvider.value(value: one, child: const ViewSwitcher()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('All wallets'), findsNothing);
    port.views = [...port.views, _secondView];
    port.emitChange();
    await tester.pumpAndSettle();
    expect(find.text('All wallets'), findsOneWidget);
    await tester.tap(find.text('All wallets'));
    await tester.pumpAndSettle();
    expect(find.text('In use'), findsOneWidget);
    await tester.tap(find.text('Cold storage'));
    await tester.pumpAndSettle();
    expect(port.calls, ['activate:cold']);
  });

  testWidgets('excluded semantics still carry their action, view tiles are '
      'named and the delete sheet is a header', (tester) async {
    final semantics = tester.ensureSemantics();
    port = FakeViewsPort()..views = [FakeViewsPort().views.single, _secondView];
    final switcher = viewsCubit(port, loadWallets: false);
    addTearDown(switcher.close);
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: BlocProvider.value(
            value: switcher,
            child: const ViewSwitcher(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.bySemanticsLabel('Switch view')),
      matchesSemantics(
        label: 'Switch view',
        value: 'All wallets',
        isButton: true,
        hasTapAction: true,
      ),
    );
    await tester.tap(find.text('All wallets'));
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.bySemanticsLabel('Switch to Cold storage')),
      matchesSemantics(
        label: 'Switch to Cold storage',
        isButton: true,
        hasTapAction: true,
        hasSelectedState: true,
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpMirage(tester);
    expect(find.bySemanticsLabel('Cold storage, PIN'), findsOneWidget);
    await tester.tap(find.text('Cold storage'));
    await tester.pumpAndSettle();
    await tapText(tester, 'Delete this view');
    final header = tester.getSemantics(
      find.bySemanticsLabel(RegExp('^Delete “Cold storage”')),
    );
    expect(header.flagsCollection.isHeader, isTrue);
    semantics.dispose();
  });

  test('a closed gate contributes no route and no widget', () {
    final feature = ViewsFeature.forPort(
      port,
      enabled: false,
      readRouteAccess: _open,
    );
    expect(feature.routes, isEmpty);
    expect(feature.switcher(), isA<SizedBox>());
    final open = ViewsFeature.forPort(
      port,
      enabled: true,
      readRouteAccess: _open,
    );
    expect(open.routes, hasLength(1));
  });
}
