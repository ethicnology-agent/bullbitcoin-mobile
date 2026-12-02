import 'package:bull_ui/bull_ui.dart';

import '../../generated/l10n/views_localizations.dart';
import '../domain/entities/linked_account.dart';
import '../domain/entities/view_wallet.dart';
import 'views_chrome.dart';
import 'views_host.dart';

/// One wallet: its name, what it is and, when the host gives it, its balance.
final class WalletRow extends StatelessWidget {
  final ViewWallet wallet;
  final ViewsHost host;
  final Widget? leading;
  final VoidCallback? onTap;

  const WalletRow({
    super.key,
    required this.wallet,
    required this.host,
    this.leading,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final type = context.bullType;
    final trailing = host.walletTrailing?.call(context, wallet.id);
    return BullBorderedTile(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          children: [
            if (leading case final leading?) ...[
              leading,
              const Gap(BullSpacing.xs),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(walletName(context, wallet), style: type.body),
                  const Gap(BullSpacing.xxs),
                  Text(
                    walletKind(context, wallet),
                    style: type.caption.copyWith(
                      color: context.bull.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (trailing != null) ...[const Gap(BullSpacing.xs), trailing],
          ],
        ),
      ),
    );
  }
}

/// A wallet to select for a new view: one named, actionable, checked control.
/// The checkbox is drawn but kept out of the semantics; the row carries the
/// state and the action.
final class SelectableWalletRow extends StatelessWidget {
  final ViewWallet wallet;
  final ViewsHost host;

  /// The other wallets of the same seed, selected with this one.
  final int siblings;
  final bool checked;
  final VoidCallback onToggle;

  const SelectableWalletRow({
    super.key,
    required this.wallet,
    required this.host,
    required this.siblings,
    required this.checked,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    final name = walletName(context, wallet);
    return Semantics(
      container: true,
      button: true,
      checked: checked,
      label: siblings == 0
          ? name
          : l10n.viewsWalletWithSiblings(name, siblings),
      excludeSemantics: true,
      onTap: onToggle,
      child: WalletRow(
        wallet: wallet,
        host: host,
        onTap: onToggle,
        leading: ExcludeSemantics(
          child: BullCheckbox(checked: checked, onChanged: (_) => onToggle()),
        ),
      ),
    );
  }
}

/// An account derived from a seed outside the wallet list (Silent Payments,
/// Ark). It is selected with its seed, so its row toggles the seed's unit and
/// shows the same checked state; its caption says it is shared by every view
/// and turned off once views have a PIN.
final class LinkedAccountRow extends StatelessWidget {
  final LinkedAccount account;
  final bool checked;
  final VoidCallback onToggle;

  const LinkedAccountRow({
    super.key,
    required this.account,
    required this.checked,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    final name = switch (account.kind) {
      LinkedAccountKind.silentPayments => l10n.viewsLinkedSilentPayments,
      LinkedAccountKind.ark => l10n.viewsLinkedArk,
    };
    final caption = l10n.viewsLinkedCaption;
    return Semantics(
      container: true,
      button: true,
      checked: checked,
      label: l10n.viewsLinkedLabel(name, caption),
      excludeSemantics: true,
      onTap: onToggle,
      child: BullBorderedTile(
        onTap: onToggle,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Row(
            children: [
              BullCheckbox(checked: checked, onChanged: (_) => onToggle()),
              const Gap(BullSpacing.xs),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(name, style: context.bullType.body),
                    const Gap(BullSpacing.xxs),
                    Text(
                      caption,
                      style: context.bullType.caption.copyWith(
                        color: context.bull.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
