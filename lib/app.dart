import 'package:bb_mobile/session_transition.dart';
import 'package:notifications/payment_store.dart' show PaymentNotificationStore;
import 'package:secrets/storage.dart' show SecretsInventory;
import 'package:silent/setup.dart' show SilentFeature;

import 'package:access/access.dart' show Access, AccessPrivacyVeil;
import 'package:send/setup.dart' show SendLocalizations;
import 'package:coins/setup.dart' show CoinsLocalizations;
import 'package:send/send.dart' show Consolidation;
import 'package:spend/spend.dart' show Spend;
import 'package:startup/setup.dart';
import 'package:bb_mobile/generated/novlang/novlang_all_seed_view_localizations.dart';
import 'package:bb_mobile/generated/novlang/novlang_bull_exchange_localizations.dart';
import 'package:bip85/bip85.dart';
import 'package:address_view/routes.dart' show AddressViewLocalizations;
import 'package:backups/backups.dart';
import 'package:backup_metadata/backup_metadata_ui.dart'
    show backupMetadataLocalizationsDelegate;
import 'package:backup_metadata/setup.dart' show BackupMetadataFeature;
import 'package:bb_mobile/generated/novlang/novlang_bitcoin_price_localizations.dart';
import 'package:bb_mobile/generated/novlang/novlang_label_editor_localizations.dart';
import 'package:bb_mobile/generated/novlang/novlang_receive_localizations.dart';
import 'package:bb_mobile/generated/novlang/novlang_settings_localizations.dart';
import 'package:bb_mobile/generated/novlang/novlang_swap_localizations.dart';
import 'package:network/setup.dart' show NetworkLocalizations;
import 'package:bull_exchange/bull_exchange.dart' show ExchangeSessionScope;
import 'package:btc_map/btc_map.dart';
import 'package:bull_quick_actions/bull_quick_actions.dart';
import 'package:bull_recoverbull/bull_recoverbull.dart';
import 'package:mempool/mempool.dart';

import 'dart:async';

import 'package:preferences/preferences.dart';
import 'package:exchange/exchange.dart' show Exchange;
import 'package:bull_ui/app_theme.dart';
import 'package:bitcoin_price/bitcoin_price.dart';
import 'package:settings/settings.dart';
import 'package:bb_mobile/generated/novlang/novlang_app_localizations.dart';
import 'package:bb_mobile/generated/novlang/novlang_announcements_localizations.dart';
import 'package:bb_mobile/generated/novlang/novlang_quick_actions_localizations.dart';
import 'package:bb_mobile/localizations.dart';
import 'package:bull_ark/ark_foreground_setup.dart';
import 'package:bb_mobile/locator.dart';
import 'package:bb_mobile/network_banner.dart';
import 'package:startup/startup.dart';
import 'package:bb_mobile/router.dart';
import 'package:bull_logger/bull_logger.dart';
import 'package:bull_reporting/statistics.dart';
import 'package:bull_logs/bull_logs.dart';
import 'package:bull_payjoin/bull_payjoin.dart';
import 'package:bull_tor/tor_adapter.dart' as tor;
import 'package:bull_ui/bull_ui.dart'
    show BullSupportScope, bullUiLocalizationsDelegate;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show appFlavor;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:novlang/novlang.dart';
import 'package:primitives/primitives.dart' show Failure, NetworkEnv, Result;
import 'package:onboarding/onboarding.dart';
import 'package:onboarding/setup.dart';

@visibleForTesting
void resumePayjoinsOnAppResume(
  AppLifecycleState state,
  ForegroundWalletStartup startup,
) {
  if (state == AppLifecycleState.resumed) {
    startup.resumePayjoins();
  }
}

@visibleForTesting
Future<void> retireSessionHooks({
  required Future<void> Function() stopEngines,
  required Future<Result<void, Failure>> Function() closeSilent,
  required Future<Result<void, Failure>> Function()? withdrawNotifications,
}) async {
  (SessionEngineRestartRequired, StackTrace)? restartRequired;

  Future<void> confirmEngineStop() async {
    try {
      await stopEngines();
    } on SessionEngineRestartRequired catch (error, stackTrace) {
      restartRequired = (error, stackTrace);
    }
  }

  try {
    await Future.wait([
      confirmEngineStop(),
      _confirmRetirement(closeSilent, 'Silent session cleanup failed'),
      if (withdrawNotifications != null)
        _confirmRetirement(
          withdrawNotifications,
          'Session notification withdrawal failed',
        ),
    ]);
  } finally {
    if (restartRequired case (final error, final stackTrace)) {
      Error.throwWithStackTrace(error, stackTrace);
    }
  }
}

@visibleForTesting
Future<void> confirmStartupNotificationWithdrawal({
  required Future<Result<bool, Failure>> Function() mirageActive,
  required Future<Result<void, Failure>> Function() withdrawAll,
}) async {
  if (await mirageActive() case Ok(value: false)) return;
  await _confirmRetirement(
    withdrawAll,
    'Startup notification withdrawal failed',
  );
}

Future<void> _confirmRetirement(
  Future<Result<void, Failure>> Function() operation,
  String failureMessage,
) async {
  if (await operation() is Ok) return;
  for (final delay in [250, 500]) {
    await Future<void>.delayed(Duration(milliseconds: delay));
    if (await operation() is Ok) return;
  }
  log.warning(failureMessage);
  throw StateError(failureMessage);
}

class BullBitcoinWalletApp extends StatefulWidget {
  const BullBitcoinWalletApp({super.key});

  @override
  State<BullBitcoinWalletApp> createState() => _BullBitcoinWalletAppState();
}

class _BullBitcoinWalletAppState extends State<BullBitcoinWalletApp> {
  late final AppLifecycleListener _listener;
  late final tor.TorLifecycleController _torLifecycleController;
  var _locked = false;
  var _hasReplacedSession = false;

  @override
  void initState() {
    super.initState();

    _torLifecycleController = locator<tor.TorLifecycleController>()..start();
    // Initialize the AppLifecycleListener class and pass callbacks
    _listener = AppLifecycleListener(onStateChange: _onStateChanged);
    final state = WidgetsBinding.instance.lifecycleState;
    Statistics.instance.setForeground(
      state == null || state == AppLifecycleState.resumed,
    );
  }

  @override
  void dispose() {
    // Do not forget to dispose the listener
    _listener.dispose();
    Statistics.instance.setForeground(false);
    if (locator.isRegistered<PayjoinLifecycle>()) {
      unawaited(locator<PayjoinLifecycle>().dispose());
    }
    _torLifecycleController.dispose();

    super.dispose();
  }

  Future<void> _retireSession() async {
    _locked = true;
    AppRouter.backupReturn.clear();
    final startup = locator<ForegroundWalletStartup>()..onLockChanged(true);
    if (locator.isRegistered<ArkForegroundHost>()) {
      locator<ArkForegroundHost>().invalidate();
    }
    await retireSessionHooks(
      stopEngines: startup.waitForSessionEngines,
      closeSilent: locator<SilentFeature>().closeForViewChange,
      withdrawNotifications: locator.isRegistered<PaymentNotificationStore>()
          ? locator<PaymentNotificationStore>().withdrawAll
          : null,
    );
  }

  void _resumeSession() {
    _locked = false;
    locator<ForegroundWalletStartup>().onLockChanged(false);
  }

  void _replaceSession(bool locked) {
    AppRouter.replaceSession(locked: locked);
    _hasReplacedSession = true;
    if (!locked) {
      _resumeSession();
      locator<ForegroundWalletStartup>().confirmUnlock();
    }
  }

  // Overview schedules its own resume sync through its lifecycle listener.
  void _onStateChanged(AppLifecycleState state) {
    Statistics.instance.setForeground(state == AppLifecycleState.resumed);
    log.info(state.name);
    if (locator.isRegistered<Access>()) {
      locator<Access>().onLifecycle(state);
    }
    // A locked app resumes no engine: they would only be refused by Secrets.
    if (!_locked && locator.isRegistered<ForegroundWalletStartup>()) {
      resumePayjoinsOnAppResume(state, locator<ForegroundWalletStartup>());
    }
    if (!_locked &&
        state == AppLifecycleState.resumed &&
        locator.isRegistered<BackupMetadataFeature>()) {
      unawaited(locator<BackupMetadataFeature>().trigger.onResumed());
    }
    if (!_locked &&
        state == AppLifecycleState.resumed &&
        locator.isRegistered<ArkForegroundHost>()) {
      unawaited(locator<ArkForegroundHost>().resume());
    }
    // iOS lifecycle is `active → inactive → hidden → paused`. The user can
    // force-quit from the app switcher during `inactive` and skip both the
    // `hidden` and `paused` flushes, so flush there too.
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      log.flush();
    }
  }

  @override
  Widget build(BuildContext context) => SessionTransition(
    session: locator<SecretsInventory>().foregroundSession,
    prepareInitialSession: locator.isRegistered<PaymentNotificationStore>()
        ? () => confirmStartupNotificationWithdrawal(
            mirageActive: locator<SecretsInventory>().viewScope.mirageActive,
            withdrawAll: locator<PaymentNotificationStore>().withdrawAll,
          )
        : null,
    endSession: _retireSession,
    replace: _replaceSession,
    onUnlock: _resumeSession,
    builder: _buildSession,
  );

  Widget _buildSession(BuildContext context) {
    Device.init(context);

    final app = locator<Settings>().provide(
      child: _withColdStartup(
        ExchangeSessionScope(
          exchange: () => locator<Exchange>(),
          preferences: () => locator<Preferences>(),
          child: MultiBlocListener(
            listeners: [
              Settings.failureListener(
                resolveOverlay: () =>
                    AppRouter.rootNavigatorKey.currentState?.overlay,
              ),
              Settings.onEnvironmentChanged(
                onChanged: (context) async {
                  // Ark pages must not act for the previous network's wallet.
                  if (locator.isRegistered<ArkForegroundHost>()) {
                    locator<ArkForegroundHost>().invalidate();
                  }
                  await refreshMountedWallets();
                  final _ = await locator<Exchange>().resolveAccess();
                },
              ),
            ],
            child: Settings.appearance(
              builder: (context, data) {
                final (language, themeMode, isSuperuser) = data;
                final novlangPolicy = resolveNovlangPolicy(
                  defaultTargetPlatform,
                  isSuperuser,
                );
                final systemBrightness = MediaQuery.platformBrightnessOf(
                  context,
                );
                final effectiveThemeMode = themeMode ?? AppThemeMode.system;

                late final AppThemeType appThemeType;
                switch (effectiveThemeMode) {
                  case AppThemeMode.light:
                    appThemeType = AppThemeType.light;
                  case AppThemeMode.dark:
                    appThemeType = AppThemeType.dark;
                  case AppThemeMode.system:
                    appThemeType = systemBrightness == .dark
                        ? AppThemeType.dark
                        : AppThemeType.light;
                }

                return AppliedNetworkBuilder(
                  selected: Settings.networkOf(context),
                  builder: (context, appliedNetwork) => MultiRepositoryProvider(
                    providers: [
                      RepositoryProvider<MempoolLinks>.value(
                        value: locator<Mempool>().links,
                      ),
                      RepositoryProvider<Consolidation>(
                        create: (_) => Consolidation.open(locator<Spend>()),
                      ),
                    ],
                    child: MaterialApp.router(
                      title: 'BullBitcoin Wallet',
                      debugShowCheckedModeBanner:
                          kDebugMode &&
                          appliedNetwork != NetworkEnv.testnet &&
                          appliedNetwork != NetworkEnv.regtest,
                      routerConfig: AppRouter.router,
                      theme: AppTheme.themeData(appThemeType),
                      locale: language?.locale,
                      localizationsDelegates: [
                        StartupLocalizations.delegate,
                        SendLocalizations.delegate,
                        CoinsLocalizations.delegate,
                        NovlangReceiveLocalizationsDelegate(novlangPolicy),
                        AddressViewLocalizations.delegate,
                        NovlangLabelEditorLocalizationsDelegate(novlangPolicy),
                        NovlangAnnouncementsLocalizationsDelegate(
                          novlangPolicy,
                        ),
                        NovlangBitcoinPriceLocalizationsDelegate(novlangPolicy),
                        NovlangSettingsLocalizationsDelegate(novlangPolicy),
                        NovlangSwapLocalizationsDelegate(novlangPolicy),
                        NovlangExchangeLocalizationsDelegate(novlangPolicy),
                        NovlangOnboardingLocalizationsDelegate(novlangPolicy),
                        ...novlangLocalizationsDelegates(novlangPolicy),
                        LogsLocalizations.delegate,
                        NetworkLocalizations.delegate,
                        BtcMapFeature.localizationsDelegate,
                        BackupsFeature.localizationsDelegate,
                        NovlangQuickActionsLocalizationsDelegate(
                          novlangPolicy,
                          const QuickActionsFallbackDelegate(),
                        ),
                        Bip85Localizations.delegate,
                        NovlangAllSeedViewLocalizationsDelegate(novlangPolicy),
                        bullUiLocalizationsDelegate,
                        backupMetadataLocalizationsDelegate,
                        ...RecoverBullFeature.localizationsDelegates,
                      ],
                      supportedLocales: AppLocalizations.supportedLocales,
                      builder: (context, child) {
                        if (child == null) return const SizedBox.shrink();
                        // keyboard_actions still uses SDK Material widgets;
                        // the official bridge supports this transition.
                        final app = AccessPrivacyVeil(
                          // ignore: deprecated_member_use
                          child: MaterialUiCompatibilityBridge(
                            child: Settings.amountScope(
                              navigatorKey: AppRouter.rootNavigatorKey,
                              child: BullSupportScope(
                                onContactSupport: Support.contactSupport,
                                child: _gateStartup(context, child),
                              ),
                            ),
                          ),
                        );
                        return networkBanner(
                          context: context,
                          network: appliedNetwork,
                          beta: appFlavor == 'beta',
                          child: app,
                        );
                      },
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    return locator<BitcoinPriceFeature>().providePrices(child: app);
  }

  Widget _withColdStartup(Widget session) {
    if (_hasReplacedSession) return session;
    return locator<StartupFeature>().scope(
      onWalletsReady: (context) async {
        await refreshMountedWallets();
        final _ = await locator<Exchange>().resolveAccess();
      },
      child: session,
    );
  }

  Widget _gateStartup(BuildContext context, Widget child) {
    final app = locator<RecoverBullFeature>().withAlerts(
      child,
      onOpen: () => AppRouter.router.pushNamed('recoverbullFlows'),
    );
    if (_hasReplacedSession) return app;
    return locator<StartupFeature>().gate(
      logs: () => locator<LogsFacade>(),
      splash: locator<OnboardingFeature>().buildLoadingSplash(context),
      openOnboarding: () => OnboardingNavigation.go(AppRouter.router),
      onUnlocked: () => AppLocator.startWalletsAfterUnlock(locator),
      app: app,
    );
  }
}
