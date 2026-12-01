import 'package:bull_ui/bull_ui.dart';

import '../../l10n/context_localizations.dart';

/// Shown instead of a RecoverBull flow reached while RecoverBull is off (R3).
class RecoverBullUnavailablePage extends StatelessWidget {
  const RecoverBullUnavailablePage({super.key});

  @override
  Widget build(BuildContext context) => BullScaffold(
    body: SafeArea(
      child: Column(
        children: [
          BullTopBar(
            title: context.loc.recoverbullSettingsTitle,
            onBack: () => Navigator.of(context).maybePop(),
          ),
          Padding(
            padding: const EdgeInsets.all(24),
            child: BullText(
              context.loc.recoverbullUnavailable,
              style: context.bullType.body,
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    ),
  );
}
