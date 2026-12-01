import 'package:bb_mobile/generated/flutter_gen/assets.gen.dart';
import 'package:bb_mobile/localizations.dart';
import 'package:bitcoin_price/bitcoin_price.dart';
import 'package:bitcoin_price/testing.dart';
import 'package:bull_ui/app_theme.dart';
import 'package:bull_ui/bull_ui.dart'
    show
        BullAmount,
        BullAmountScope,
        BullAmountSnapshot,
        BullHeaderBackground,
        BullQuickActionBar,
        BullShimmerBox,
        bullUiLocalizationsDelegate;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:overview/overview.dart';
import 'package:primitives/primitives.dart' show BitcoinUnit;

const _actionsKey = ValueKey('home-quick-actions');

Future<void> _pump(
  WidgetTester tester, {
  int? total = 12345,
  bool? hide = false,
  bool chart = false,
  VoidCallback? closeChart,
  double scale = 1,
  ImageProvider? darkBackground,
  Widget? title,
  EdgeInsets padding = EdgeInsets.zero,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.themeData(AppThemeType.light),
      localizationsDelegates: const [
        bullUiLocalizationsDelegate,
        ...appLocalizationsDelegates,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: MultiBlocProvider(
        providers: [
          BitcoinPriceFixture.prices(
            amountDisplay: (
              bitcoinUnit: BitcoinUnit.sats,
              currencyCode: 'CAD',
              hideAmounts: false,
            ),
            currency: 'CAD',
            bitcoinPrice: 100000,
          ),
        ],
        child: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(
              size: const Size(360, 800),
              padding: padding,
              textScaler: TextScaler.linear(scale),
            ),
            child: BullAmountScope(
              snapshot: const BullAmountSnapshot(
                unit: BitcoinUnit.sats,
                hideAmounts: false,
                isReady: true,
              ),
              writeUnit: (_) async => true,
              child: SingleChildScrollView(
                child: SizedBox(
                  width: 360,
                  child: WalletHomeTopSection(
                    background: AssetImage(Assets.backgrounds.bgRed.path),
                    darkBackground: darkBackground,
                    title: title,
                    totalSat: total,
                    isLoading: false,
                    hideAmounts: hide,
                    onCurrencyChanged: (_, _) {},
                    showChart: chart,
                    chart: const Text('Price history'),
                    closeChartLabel: 'Back to balance',
                    onCloseChart: closeChart ?? () {},
                    actions: Builder(
                      builder: (context) => SizedBox(
                        key: _actionsKey,
                        height: BullQuickActionBar.heightOf(context),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 350));
}

void main() {
  testWidgets('unknown balance differs from a proven zero', (tester) async {
    await _pump(tester, total: null);
    // An unknown total is a balance still being produced, never a failure
    // message in the header: failures belong to the home warnings banner.
    expect(find.text('Balance unavailable'), findsNothing);
    expect(find.byType(BullShimmerBox), findsOneWidget);
    expect(find.byType(BullAmount), findsNothing);
    expect(find.byType(HomeFiatBalance), findsNothing);
    await _pump(tester, total: 0);
    expect(find.text('0 sats'), findsOneWidget);
    expect(find.text('Balance unavailable'), findsNothing);
    expect(find.byType(HomeFiatBalance), findsOneWidget);
    expect(find.byType(EyeToggle), findsNothing);
  });

  testWidgets('unknown or hidden preferences do not expose BTC or fiat', (
    tester,
  ) async {
    await _pump(tester);
    final visibleFiat = tester.widget<FiatAmountText>(
      find.byType(FiatAmountText),
    );
    expect(find.text('12,345 sats'), findsOneWidget);
    expect(visibleFiat.hideAmounts, isFalse);
    final quote = visibleFiat.formattedAmount;
    if (quote == null) throw StateError('Expected a readable fiat quote');
    for (final hide in <bool?>[true, null]) {
      await _pump(tester, hide: hide);
      expect(find.text('12,345 sats'), findsNothing);
      expect(find.text(quote), findsNothing);
      expect(
        tester.widget<FiatAmountText>(find.byType(FiatAmountText)).hideAmounts,
        isTrue,
      );
      expect(
        find.byType(BullShimmerBox),
        hide == null ? findsOneWidget : findsNothing,
      );
    }
  });

  testWidgets(
    'chart replaces the amounts and closes via its translated label',
    (tester) async {
      var closed = false;
      await _pump(tester);
      await _pump(tester, chart: true, closeChart: () => closed = true);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Price history'), findsOneWidget);
      expect(find.byType(BullAmount), findsNothing);
      await tester.tap(find.byTooltip('Back to balance'));
      expect(closed, isTrue);
    },
  );

  testWidgets('hands the dark background to the header backdrop', (
    tester,
  ) async {
    final dark = AssetImage(Assets.backgrounds.bgLong.path);
    await _pump(tester, darkBackground: dark);
    final backdrop = tester.widget<BullHeaderBackground>(
      find.byType(BullHeaderBackground),
    );
    expect(backdrop.image, AssetImage(Assets.backgrounds.bgRed.path));
    expect(backdrop.darkImage, dark);
  });

  testWidgets('background retains its quick-action overhang with large text', (
    tester,
  ) async {
    await _pump(tester, scale: 1.5);
    expect(tester.takeException(), isNull);
    final background = tester.getRect(find.byType(BullHeaderBackground));
    final actions = tester.getRect(find.byKey(_actionsKey));
    expect(
      background.height,
      greaterThanOrEqualTo(
        WalletHomeTopSection.minBackgroundHeight(
          tester.element(find.byType(WalletHomeTopSection)),
        ),
      ),
    );
    expect(background.bottom, closeTo(actions.center.dy, 0.01));
  });

  group('title slot', () {
    const status = EdgeInsets.only(top: 40);
    const titleKey = ValueKey('home-title');

    testWidgets('sits under the app bar, above the balance, in onPrimary', (
      tester,
    ) async {
      await _pump(tester, padding: status);
      final historical = tester.getRect(find.byType(BullAmount));
      await _pump(
        tester,
        padding: status,
        title: const SizedBox(
          key: titleKey,
          height: 48,
          child: Row(children: [Text('Cold storage'), Icon(Icons.expand_more)]),
        ),
      );
      final title = tester.getRect(find.byKey(titleKey));
      final balance = tester.getRect(find.byType(BullAmount));
      expect(title.top, status.top + kToolbarHeight);
      expect(balance.top, greaterThanOrEqualTo(title.bottom));
      expect(balance.top, greaterThanOrEqualTo(historical.top));
      final context = tester.element(find.text('Cold storage'));
      expect(
        DefaultTextStyle.of(context).style.color,
        context.appColors.onPrimary,
      );
      expect(
        IconTheme.of(tester.element(find.byIcon(Icons.expand_more))).color,
        context.appColors.onPrimary,
      );
    });

    for (final inset in [0.0, 40.0, 59.0]) {
      testWidgets('an empty title leaves the balance where it was under a '
          '$inset dp inset', (tester) async {
        final padding = EdgeInsets.only(top: inset);
        await _pump(tester, padding: padding);
        final historical = tester.getRect(find.byType(BullAmount));
        final background = tester.getRect(find.byType(BullHeaderBackground));
        await _pump(tester, padding: padding, title: const SizedBox.shrink());
        expect(tester.getRect(find.byType(BullAmount)), historical);
        expect(tester.getRect(find.byType(BullHeaderBackground)), background);
      });
    }
  });
}
