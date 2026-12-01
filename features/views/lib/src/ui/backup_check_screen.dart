import 'package:bull_ui/bull_ui.dart';
import 'package:primitives/primitives.dart';

import '../../generated/l10n/views_localizations.dart';
import 'views_chrome.dart';

/// The seeds the inventory listed as lacking a tested backup, and nothing
/// else. One action opens the host's backup test, which cannot target a given
/// seed; the list is read again when it returns.
final class BackupCheckScreen extends StatelessWidget {
  final List<Fingerprint> missing;

  /// The first PIN, which protects every view.
  final bool everyView;
  final bool busy;
  final VoidCallback onBack;
  final Future<void> Function() onTestBackup;
  final VoidCallback onContinue;

  const BackupCheckScreen({
    super.key,
    required this.missing,
    required this.everyView,
    required this.busy,
    required this.onBack,
    required this.onTestBackup,
    required this.onContinue,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    return BullScaffold(
      appBar: viewsTopBar(l10n.viewsBackupTitle, onBack: onBack),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          BullAlertCard(
            title: l10n.viewsBackupAlert,
            body: everyView
                ? l10n.viewsBackupEveryView
                : l10n.viewsBackupWayBack,
          ),
          const Gap(16),
          // The host's backup test chooses its seed itself and cannot be
          // pointed at one fingerprint, so one action covers the list, which
          // is read again when it returns.
          for (final seed in missing) ...[
            BullBorderedTile(
              child: Text(
                seedLabel(context, seed),
                style: context.bullType.body,
              ),
            ),
            const Gap(8),
          ],
          if (missing.isNotEmpty) ...[
            const Gap(4),
            BullButton.secondary(
              label: l10n.viewsBackupTestAll,
              onPressed: busy ? null : onTestBackup,
            ),
            const Gap(8),
          ],
          if (missing.isEmpty) ...[
            Text(l10n.viewsBackupAllTested, style: context.bullType.body),
            const Gap(8),
          ],
          const Gap(12),
          BullButton.primary(
            label: l10n.viewsContinue,
            onPressed: busy || missing.isNotEmpty ? null : onContinue,
          ),
        ],
      ),
    );
  }
}
