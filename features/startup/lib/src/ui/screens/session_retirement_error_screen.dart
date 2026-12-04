import 'package:bull_ui/app_theme.dart';
import 'package:bull_ui/bull_ui.dart'
    show BullErrorState, BullSpacing, BullText, BullTextRole;
import 'package:material_ui/material_ui.dart';
import 'package:startup/generated/l10n/startup_localizations.dart';

/// Shown while replacing the previous wallet session is unsafe.
final class SessionRetirementErrorScreen extends StatelessWidget {
  final VoidCallback? onRetry;
  final Locale? locale;

  const SessionRetirementErrorScreen({
    super.key,
    required this.onRetry,
    this.locale,
  });

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    localizationsDelegates: [
      StartupLocalizations.delegate,
      ...GlobalMaterialLocalizations.delegates,
    ],
    locale: locale,
    supportedLocales: StartupLocalizations.supportedLocales,
    theme: AppTheme.themeData(AppThemeType.light),
    darkTheme: AppTheme.themeData(AppThemeType.dark),
    home: Builder(
      builder: (context) {
        final loc = StartupLocalizations.of(context);
        final retry = onRetry;
        return Scaffold(
          body: SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(BullSpacing.lg),
                child: retry == null
                    ? Semantics(
                        header: true,
                        child: BullText(
                          loc.sessionRestartRequired,
                          textAlign: TextAlign.center,
                          role: BullTextRole.body,
                        ),
                      )
                    : BullErrorState(
                        message: loc.oopsSomethingWentWrong,
                        retryLabel: loc.retry,
                        onRetry: retry,
                      ),
              ),
            ),
          ),
        );
      },
    ),
  );
}
