import 'package:bull_ui/app_theme.dart';
import 'package:bull_ui/bull_ui.dart' show BullSettingsEntryItem;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:preferences/preferences.dart';
import 'package:primitives/primitives.dart' show BitcoinUnit, NetworkEnv;
import 'package:secrets/storage.dart' show multiViewSupported;
import 'package:settings/generated/l10n/settings_localizations_en.dart';
import 'package:settings/testing.dart';
import 'package:views/views.dart' show ViewsRouteData;

import 'search_registry.dart';

class _Settings extends Mock implements SettingsCubit {}

/// Runs in both builds: the ordinary one, where Mirage never appears, and the
/// one compiled with `--dart-define=BULL_MULTI_VIEW=true`
/// (`make secrets-multiview-test`), where only a superuser in developer mode
/// sees it.
void main() {
  bool expected({required bool superuser, required bool devMode}) =>
      multiViewSupported && superuser && devMode;

  for (final superuser in [false, true]) {
    for (final devMode in [false, true]) {
      final shown = expected(superuser: superuser, devMode: devMode);

      test('the registry ${shown ? 'lists' : 'omits'} Mirage for superuser '
          '$superuser, developer mode $devMode', () {
        final items = buildSettingsItems(
          localization: SettingsLocalizationsEn(),
          isSuperuser: superuser,
          isDevModeEnabled: devMode,
          environment: NetworkEnv.mainnet,
        );
        final mirage = items.where((item) => item.id == SettingsItemId.mirage);
        expect(mirage, hasLength(shown ? 1 : 0));
        expect(
          searchRegistry(items, 'decoy').map((item) => item.id),
          shown ? contains(SettingsItemId.mirage) : isEmpty,
        );
        if (!shown) return;
        final item = mirage.single;
        expect(item.title, 'Mirage');
        expect(item.section, SettingsItemSection.wallet);
        expect(item.path, ['Settings', 'Wallet', 'Mirage']);
        expect(item.isSuperuser, isTrue);
      });

      testWidgets('wallet settings ${shown ? 'show' : 'hide'} Mirage for '
          'superuser $superuser, developer mode $devMode', (tester) async {
        final cubit = _Settings();
        when(() => cubit.state).thenReturn(
          SettingsState(
            storedSettings: SettingsEntity(
              environment: Environment.mainnet,
              bitcoinUnit: BitcoinUnit.sats,
              currencyCode: 'USD',
              isSuperuser: superuser,
              isDevModeEnabled: devMode,
            ),
          ),
        );
        when(() => cubit.stream).thenAnswer((_) => const Stream.empty());
        when(cubit.checkSpWalletSetup).thenAnswer((_) async {});
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (context, state) => const WalletSettingsScreen(),
            ),
            GoRoute(
              name: ViewsRouteData.name,
              path: ViewsRouteData.path,
              builder: (context, state) => const Text('Mirage destination'),
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          BlocProvider<SettingsCubit>.value(
            value: cubit,
            child: MaterialApp.router(
              theme: AppTheme.themeData(AppThemeType.light),
              routerConfig: router,
              localizationsDelegates: settingsTestLocalizationsDelegates,
              supportedLocales: SettingsLocalizations.supportedLocales,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final tile = find.widgetWithText(BullSettingsEntryItem, 'Mirage');
        if (!shown) {
          expect(tile, findsNothing);
          return;
        }
        await tester.scrollUntilVisible(tile, 200);
        expect(tester.widget<BullSettingsEntryItem>(tile).isSuperUser, isTrue);
        await tester.tap(tile);
        await tester.pumpAndSettle();
        expect(find.text('Mirage destination'), findsOneWidget);
      });
    }
  }
}
