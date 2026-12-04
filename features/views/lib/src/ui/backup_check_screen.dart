import 'package:bull_ui/bull_ui.dart';
import 'package:primitives/primitives.dart';

import '../../generated/l10n/views_localizations.dart';
import 'views_chrome.dart';

/// The seeds the inventory listed as lacking a tested backup, and nothing
/// else. One action opens the host's backup test, which cannot target a given
/// seed; the list is read again when it returns. Without that flow the list
/// is shown with no action.
final class BackupCheckScreen extends StatelessWidget {
  final List<Fingerprint> missing;

  /// The first PIN, which protects every view.
  final bool everyView;
  final bool busy;
  final VoidCallback onBack;
  final Future<void> Function()? onTestBackup;
  final VoidCallback onContinue;

  /// Why the backups could not be read again; the list is then unknown, so
  /// it is not shown, and only a retry is offered.
  final String? error;
  final VoidCallback onRetry;

  const BackupCheckScreen({
    super.key,
    required this.missing,
    required this.everyView,
    required this.busy,
    required this.onBack,
    this.onTestBackup,
    required this.onContinue,
    required this.onRetry,
    this.error,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    return BullScaffold(
      appBar: viewsTopBar(l10n.viewsBackupTitle, onBack: onBack),
      body: ListView(
        padding: const EdgeInsets.all(BullSpacing.md),
        children: [
          BullAlertCard(
            title: l10n.viewsBackupAlert,
            body: everyView
                ? l10n.viewsBackupEveryView
                : l10n.viewsBackupWayBack,
          ),
          const Gap(BullSpacing.md),
          if (error case final error?) ...[
            Semantics(liveRegion: true, child: BullAlertCard(title: error)),
            const Gap(BullSpacing.xs),
            BullButton.secondary(
              label: l10n.viewsRetry,
              onPressed: busy ? null : onRetry,
            ),
          ] else ...[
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
              const Gap(BullSpacing.xs),
            ],
            if (onTestBackup case final test? when missing.isNotEmpty) ...[
              const Gap(BullSpacing.xxs),
              BullButton.secondary(
                label: l10n.viewsBackupTestAll,
                onPressed: busy ? null : test,
              ),
              const Gap(BullSpacing.xs),
            ],
            if (missing.isEmpty) ...[
              Text(l10n.viewsBackupAllTested, style: context.bullType.body),
              const Gap(BullSpacing.xs),
            ],
          ],
          const Gap(BullSpacing.sm),
          BullButton.primary(
            label: l10n.viewsContinue,
            onPressed: busy || error != null || missing.isNotEmpty
                ? null
                : onContinue,
          ),
        ],
      ),
    );
  }
}
