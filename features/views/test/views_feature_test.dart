import 'dart:async';

import 'package:bull_ui/app_theme.dart';
import 'package:bull_ui/bull_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:screen_privacy/screen_privacy.dart';
import 'package:go_router/go_router.dart';
import 'package:secrets/storage.dart' show ViewId, ViewSummary;
import 'package:views/setup.dart';
import 'package:views/src/domain/views_failure.dart';
import 'package:views/src/presentation/views_cubit.dart';
import 'package:views/src/ui/backup_check_screen.dart';
import 'package:views/src/ui/mirage_screen.dart';
import 'package:views/src/ui/view_switcher.dart';
import 'package:views/src/ui/views_host.dart';
import 'package:views/src/views_feature.dart' show mirageScreen, viewsCubit;
import 'package:views/views.dart';

import 'support/fake_views_port.dart';

Widget _app(Widget child, {AppThemeType theme = AppThemeType.light}) =>
    MaterialApp(
      theme: AppTheme.themeData(theme),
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

const _refused = "This PIN can't be set.";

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
    ViewsHost? host,
    AppThemeType theme = AppThemeType.light,
  }) async {
    phone(tester);
    cubit = viewsCubit(port);
    addTearDown(cubit.close);
    await tester.pumpWidget(
      _app(
        BlocProvider.value(
          value: cubit,
          child: mirageScreen(
            port,
            host:
                host ??
                ViewsHost(
                  onBackUp: (_) async => backups++,
                  walletTrailing: (context, id) => Text('balance-$id'),
                ),
            onBack: () {},
          ),
        ),
        theme: theme,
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

  Future<void> choosePin(WidgetTester tester, String pin) async {
    await typePin(tester, pin, 'Continue');
    await typePin(tester, pin, 'Confirm');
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

  Future<void> startCreation(WidgetTester tester, String wallet) async {
    await tapText(tester, wallet);
    await tester.tap(find.text('Create view'));
    await tester.pumpAndSettle();
  }

  void expectNoPinInState(List<String> pins) {
    for (final pin in pins) {
      expect(cubit.state.toString(), isNot(contains(pin)));
    }
  }

  void expectNoAttemptCount() {
    expect(find.textContaining('attempt'), findsNothing);
    expect(find.textContaining('remaining'), findsNothing);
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

  group('Mirage list', () {
    testWidgets('lists the view in use and its wallets grouped per seed, each '
        'with the host balance', (tester) async {
      await pumpMirage(tester);
      expect(find.text('Your view'), findsOneWidget);
      expect(find.text('All wallets'), findsOneWidget);
      expect(find.text('Seed a3f2 91c0'), findsOneWidget);
      expect(find.text('Seed 7be0 44d1'), findsOneWidget);
      expect(find.text('Watch-only wallet'), findsOneWidget);
      expect(find.text('balance-w1'), findsOneWidget);
      expect(find.text('Create view'), findsNothing);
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
      await tester.tap(find.text('Clear'));
      await tester.pumpAndSettle();
      expect(find.text('Create view'), findsNothing);
      semantics.dispose();
    });

    testWidgets('a failed wallet read is shown as a failure with a retry, '
        'never as an empty view', (tester) async {
      port.walletsFailure = const ViewsUnexpectedFailure();
      await pumpMirage(tester);
      expect(find.text('Something went wrong.'), findsOneWidget);
      expect(find.text('Secure Bitcoin'), findsNothing);
      port.walletsFailure = null;
      await tapText(tester, 'Retry');
      expect(find.text('Something went wrong.'), findsNothing);
      expect(find.text('Secure Bitcoin'), findsOneWidget);
    });

    testWidgets('a switch of view drops the selection and the wallets of the '
        'previous view', (tester) async {
      await pumpMirage(tester);
      await tester.tap(find.text('Secure Bitcoin'));
      await tester.pumpAndSettle();
      expect(find.text('Create view'), findsOneWidget);
      port
        ..views = [...port.views, _secondView]
        ..active = _secondView.id
        ..walletList = [port.walletList.last];
      port.emitChange();
      await tester.pumpAndSettle();
      expect(find.text('Create view'), findsNothing);
      expect(find.text('Secure Bitcoin'), findsNothing);
      expect(find.text('Coldcard Q'), findsOneWidget);
    });

    testWidgets('renders in the dark theme', (tester) async {
      await pumpMirage(tester, theme: AppThemeType.dark);
      expect(tester.takeException(), isNull);
      expect(find.text('All wallets'), findsOneWidget);
    });
  });

  group('creation', () {
    testWidgets('turning the first PIN on creates the view with its wallets '
        'and one PIN for every view; the PIN stays out of the cubit', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await pumpMirage(tester);
      await startCreation(tester, 'Secure Bitcoin');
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
      await choosePin(tester, '258013');
      expect(
        port.calls.last,
        'create:Everyday:${seedA.hex}::everyView(258013)',
      );
      expect(find.text('Everyday is ready'), findsOneWidget);
      expectNoPinInState(['258013']);
      semantics.dispose();
    });

    testWidgets('a mistyped confirmation asks the PIN again', (tester) async {
      await pumpMirage(tester);
      await startCreation(tester, 'Secure Bitcoin');
      await tester.enterText(find.byType(TextField), 'Everyday');
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(BullButton, 'Continue'));
      await tester.pumpAndSettle();
      await typePin(tester, '258013', 'Continue');
      await typePin(tester, '258014', 'Confirm');
      expect(
        find.text('The PINs do not match. Choose it again.'),
        findsOneWidget,
      );
      expect(port.calls.where((call) => call.startsWith('create')), isEmpty);
    });

    testWidgets('a different PIN shows the decoy tip, asks no current PIN, and '
        'a refusal reads the same whatever its reason', (tester) async {
      port = FakeViewsPort(protected: true);
      await pumpMirage(tester);
      await startCreation(tester, 'Coldcard Q');
      expect(find.byType(Switch), findsNothing);
      await tester.enterText(find.byType(TextField), 'Decoy');
      await tester.tap(find.text('Use a different PIN'));
      await tester.pumpAndSettle();
      expect(find.text('Using Mirage as a decoy?'), findsOneWidget);
      await tester.tap(find.widgetWithText(BullButton, 'Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Choose the PIN of Decoy'), findsOneWidget);
      port.refuseNext = const ViewsPinRefusedFailure();
      await choosePin(tester, '222222');
      expect(port.calls.last, 'create:Decoy::w4:own(222222)');
      expect(find.text(_refused), findsOneWidget);
      expect(find.text('Choose the PIN of Decoy'), findsOneWidget);
      expectNoAttemptCount();
      await choosePin(tester, '333333');
      expect(port.calls.last, 'create:Decoy::w4:own(333333)');
      expect(find.text('Decoy is ready'), findsOneWidget);
      expectNoPinInState(['222222', '333333']);
    });

    testWidgets('a cooldown shows the wait and no attempt count', (
      tester,
    ) async {
      port = FakeViewsPort(protected: true);
      await pumpMirage(tester);
      await startCreation(tester, 'Coldcard Q');
      await tester.enterText(find.byType(TextField), 'Decoy');
      await tester.tap(find.text('Use a different PIN'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(BullButton, 'Continue'));
      await tester.pumpAndSettle();
      port.refuseNext = const ViewsPinCooldownFailure(Duration(seconds: 61));
      await choosePin(tester, '222222');
      expect(
        find.text('Too soon for another PIN. Try again in 2 minutes.'),
        findsOneWidget,
      );
      expectNoAttemptCount();
    });

    testWidgets('an untested seed is listed alone and the host test flow is '
        'opened from it; cancelling writes nothing', (tester) async {
      port.unbackedSeeds = [seedB];
      await pumpMirage(tester);
      await startCreation(tester, 'Savings');
      await tester.enterText(find.byType(TextField), 'Savings');
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(BullButton, 'Continue'));
      await tester.pumpAndSettle();
      expect(find.byType(BackupCheckScreen), findsOneWidget);
      expect(find.text('Seed 7be0 44d1'), findsOneWidget);
      expect(find.text('Seed a3f2 91c0'), findsNothing);
      port.unbackedSeeds = const [];
      await tester.tap(find.widgetWithText(BullButton, 'Test your backups'));
      await tester.pumpAndSettle();
      expect(backups, 1);
      expect(find.text('Seed 7be0 44d1'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(MirageScreen), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(port.calls.where((call) => call.startsWith('create')), isEmpty);
    });

    testWidgets('a failed re-read after the backup test shows the failure '
        'and a retry instead of the old list', (tester) async {
      port.unbackedSeeds = [seedA];
      await pumpMirage(tester);
      await startCreation(tester, 'Secure Bitcoin');
      await tester.enterText(find.byType(TextField), 'Everyday');
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(BullButton, 'Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Seed a3f2 91c0'), findsOneWidget);
      port.unbackedFailure = const ViewsUnexpectedFailure();
      await tester.tap(find.widgetWithText(BullButton, 'Test your backups'));
      await tester.pumpAndSettle();
      expect(backups, 1);
      expect(find.text('Something went wrong.'), findsOneWidget);
      expect(find.text('Seed a3f2 91c0'), findsNothing);
      expect(
        tester
            .widget<BullButton>(find.widgetWithText(BullButton, 'Continue'))
            .disabled,
        isTrue,
      );
      port
        ..unbackedFailure = null
        ..unbackedSeeds = const [];
      await tester.tap(find.widgetWithText(BullButton, 'Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Something went wrong.'), findsNothing);
      expect(find.text('Every backup listed is tested.'), findsOneWidget);
      await tester.tap(find.widgetWithText(BullButton, 'Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Choose the PIN of every view'), findsOneWidget);
    });

    testWidgets('without the host backup flow the check offers no test', (
      tester,
    ) async {
      port.unbackedSeeds = [seedA];
      await pumpMirage(tester, host: const ViewsHost());
      await startCreation(tester, 'Secure Bitcoin');
      await tester.enterText(find.byType(TextField), 'Everyday');
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(BullButton, 'Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Seed a3f2 91c0'), findsOneWidget);
      expect(
        find.widgetWithText(BullButton, 'Test your backups'),
        findsNothing,
      );
      expect(
        tester
            .widget<BullButton>(find.widgetWithText(BullButton, 'Continue'))
            .disabled,
        isTrue,
      );
    });

    testWidgets('leaving the PIN choice returns to the form and writes '
        'nothing', (tester) async {
      await pumpMirage(tester);
      await startCreation(tester, 'Secure Bitcoin');
      await tester.enterText(find.byType(TextField), 'Everyday');
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(BullButton, 'Continue'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.byType(MirageScreen), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(port.calls.where((call) => call.startsWith('create')), isEmpty);
    });
  });

  group('detail', () {
    testWidgets('use it, a different PIN without the current one, and its '
        'deletion', (tester) async {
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
      expect(find.text('Choose the PIN of Cold storage'), findsOneWidget);
      await choosePin(tester, '333333');
      expect(port.calls.last, 'setPin:cold:333333');
      expectNoPinInState(['333333']);
      expect(
        find.text(
          'Cold storage stays open until you lock the app. Then enter its new '
          'PIN to open it.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(BullButton, 'Done'));
      await tester.pumpAndSettle();
      await tapText(tester, 'Delete this view');
      await tester.tap(find.widgetWithText(BullButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(port.calls.last, 'delete:cold');
      expect(find.byType(MirageScreen), findsOneWidget);
      expect(find.text('Cold storage'), findsNothing);
      expect(find.text('Your view'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('a switch or a deletion finishing after the user left the '
        'detail pops nothing under it', (tester) async {
      port = FakeViewsPort()
        ..views = [FakeViewsPort().views.single, _secondView];
      await pumpMirage(tester);
      await tester.tap(find.text('Cold storage'));
      await tester.pumpAndSettle();
      final activation = port.holdActivation = Completer<void>();
      await tester.tap(find.text('Use this view'));
      await tester.pump();
      await tester.pageBack();
      await tester.pumpAndSettle();
      activation.complete();
      await tester.pumpAndSettle();
      expect(port.calls, contains('activate:cold'));
      expect(find.byType(MirageScreen), findsOneWidget);
      port
        ..holdActivation = null
        ..active = const ViewId('all');
      port.emitChange();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cold storage'));
      await tester.pumpAndSettle();
      final deletion = port.holdDeletion = Completer<void>();
      await tapText(tester, 'Delete this view');
      await tester.tap(find.widgetWithText(BullButton, 'Delete'));
      await tester.pump();
      await tester.pageBack();
      await tester.pumpAndSettle();
      deletion.complete();
      await tester.pumpAndSettle();
      expect(port.calls.last, 'delete:cold');
      expect(find.byType(MirageScreen), findsOneWidget);
    });

    testWidgets('a refused deletion reads only as the generic failure, never '
        'as a reason that depends on other views', (tester) async {
      port = FakeViewsPort()
        ..views = [FakeViewsPort().views.single, _secondView];
      await pumpMirage(tester);
      await tester.tap(find.text('Cold storage'));
      await tester.pumpAndSettle();
      port.refuseNext = const ViewsUnexpectedFailure();
      await tapText(tester, 'Delete this view');
      await tester.tap(find.widgetWithText(BullButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(find.text('Something went wrong.'), findsOneWidget);
      expect(find.textContaining('other view'), findsNothing);
      expect(find.textContaining('seed'), findsNothing);
    });

    testWidgets('a refused different PIN reads neutrally, starts again, and '
        'leaves no message on the detail', (tester) async {
      port = FakeViewsPort(protected: true)
        ..views = [FakeViewsPort(protected: true).views.single, _secondView];
      await pumpMirage(tester);
      await tester.tap(find.text('Cold storage'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use a different PIN'));
      await tester.pumpAndSettle();
      port.refuseNext = const ViewsPinRefusedFailure();
      await choosePin(tester, '333333');
      expect(find.text(_refused), findsOneWidget);
      expect(find.text('Choose the PIN of Cold storage'), findsOneWidget);
      expectNoAttemptCount();
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Use this view'), findsOneWidget);
      expect(find.text(_refused), findsNothing);
    });

    testWidgets('no action removes or turns off a PIN', (tester) async {
      port = FakeViewsPort(protected: true)
        ..views = [FakeViewsPort(protected: true).views.single, _secondView];
      await pumpMirage(tester);
      for (final name in ['All wallets', 'Cold storage']) {
        await tester.tap(find.text(name).first);
        await tester.pumpAndSettle();
        expect(
          find.textContaining(
            RegExp('remove|turn off|disable', caseSensitive: false),
          ),
          findsNothing,
        );
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
    });

    testWidgets('the background switch of the view in use carries its '
        'warning', (tester) async {
      await pumpMirage(tester);
      await tester.tap(find.text('All wallets'));
      await tester.pumpAndSettle();
      expect(
        find.text('Public wallet data only. Seeds are never read.'),
        findsOneWidget,
      );
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(port.calls.last, 'background:false');
      expect(find.textContaining('notification'), findsNothing);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    });

    testWidgets('a refusal shown in a detail is gone when the detail opens '
        'again', (tester) async {
      port = FakeViewsPort()
        ..views = [FakeViewsPort().views.single, _secondView];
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
      port = FakeViewsPort()
        ..views = [FakeViewsPort().views.single, _secondView];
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
      expect(
        find.text(
          'Delete “Cold storage”? Wallets of this view that no other view '
          'holds are removed from this phone. Make sure their backups are '
          'tested.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(BullButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(port.calls.where((call) => call.startsWith('delete')), isEmpty);
    });

    testWidgets('view tiles are named with their state and the delete sheet '
        'is a header', (tester) async {
      final semantics = tester.ensureSemantics();
      port = FakeViewsPort()
        ..views = [FakeViewsPort().views.single, _secondView];
      await pumpMirage(tester);
      expect(
        tester.getSemantics(find.bySemanticsLabel('All wallets, No PIN')),
        matchesSemantics(
          label: 'All wallets, No PIN',
          isButton: true,
          hasSelectedState: true,
          isSelected: true,
          hasTapAction: true,
        ),
      );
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
  });

  group('switcher', () {
    testWidgets('is silent with one view and names the view in use with two', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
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
      expect(find.bySemanticsLabel('Switch view'), findsNothing);
      port.views = [...port.views, _secondView];
      port.emitChange();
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
      expect(find.text('In use'), findsOneWidget);
      expect(
        tester.getSemantics(find.bySemanticsLabel('Switch to Cold storage')),
        matchesSemantics(
          label: 'Switch to Cold storage',
          isButton: true,
          hasTapAction: true,
          hasSelectedState: true,
          hasEnabledState: true,
          isEnabled: true,
        ),
      );
      await tester.tap(find.text('Cold storage'));
      await tester.pumpAndSettle();
      expect(port.calls, ['activate:cold']);
      semantics.dispose();
    });

    testWidgets('draws its label and icon in the given colour', (tester) async {
      port.views = [...port.views, _secondView];
      final feature = ViewsFeature.forPort(
        port,
        developerMode: () async => true,
      );
      late Color onHeader;
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: Builder(
              builder: (context) {
                onHeader = context.appColors.onPrimary;
                return feature.switcher(color: onHeader);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.text('All wallets')).style?.color,
        onHeader,
      );
      expect(
        tester.widget<Icon>(find.byIcon(Icons.expand_more)).color,
        onHeader,
      );
    });
  });

  testWidgets('direct navigation reads developer mode at runtime', (
    tester,
  ) async {
    var developer = false;
    final feature = ViewsFeature.forPort(
      port,
      developerMode: () async => developer,
    );
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const Text('Wallet home')),
        ...feature.routes,
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: router,
        theme: AppTheme.themeData(AppThemeType.light),
        localizationsDelegates: const [
          bullUiLocalizationsDelegate,
          ViewsLocalizations.delegate,
        ],
        supportedLocales: ViewsLocalizations.supportedLocales,
      ),
    );
    router.go(ViewsRouteData.path);
    await tester.pumpAndSettle();
    expect(find.byType(MirageScreen), findsNothing);
    expect(find.text('Wallet home'), findsOneWidget);

    developer = true;
    router.go(ViewsRouteData.path);
    await tester.pumpAndSettle();
    expect(find.byType(MirageScreen), findsOneWidget);
    expect(find.text('Wallet home'), findsNothing);
  });
}
