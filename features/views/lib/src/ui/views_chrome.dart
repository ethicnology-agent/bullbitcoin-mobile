import 'package:bull_ui/bull_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:primitives/primitives.dart';

import '../../generated/l10n/views_localizations.dart';
import '../domain/entities/view_wallet.dart';

/// The top bar of the Mirage screens. [onBack] null hides the back button.
/// `BullTopBar` draws its back button on a 40 dp target, below the 48 dp the
/// accessibility rules require, so these screens use an app bar with a full
/// target until the kit's bar is fixed.
PreferredSizeWidget viewsTopBar(String title, {VoidCallback? onBack}) =>
    _ViewsTopBar(title: title, onBack: onBack);

final class _ViewsTopBar extends StatelessWidget
    implements PreferredSizeWidget {
  final String title;
  final VoidCallback? onBack;

  const _ViewsTopBar({required this.title, required this.onBack});

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final colors = context.bull;
    final back = onBack;
    return AppBar(
      backgroundColor: colors.background,
      foregroundColor: colors.text,
      surfaceTintColor: colors.background,
      scrolledUnderElevation: 0,
      centerTitle: true,
      automaticallyImplyLeading: false,
      leading: back == null
          ? null
          : IconButton(
              tooltip: MaterialLocalizations.of(context).backButtonTooltip,
              icon: const BullIcon(BullIcons.arrowBack),
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              onPressed: back,
            ),
      title: Semantics(
        header: true,
        child: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.bullType.subtitle.copyWith(color: colors.text),
        ),
      ),
    );
  }
}

/// A section title, exposed as a header.
final class ViewsSectionTitle extends StatelessWidget {
  final String text;

  const ViewsSectionTitle(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(text, style: context.bullType.subtitle),
  );
}

/// The "In use" badge.
final class ViewInUseBadge extends StatelessWidget {
  const ViewInUseBadge({super.key});

  @override
  Widget build(BuildContext context) => BullBadge(
    label: ViewsLocalizations.of(context).viewActive,
    background: context.bull.primary,
    foreground: context.bull.onPrimary,
  );
}

/// A seed fingerprint in groups of four, as the screens name a seed.
String seedLabel(BuildContext context, Fingerprint secret) {
  final hex = secret.hex;
  final groups = [
    for (var i = 0; i < hex.length; i += 4)
      hex.substring(i, i + 4 > hex.length ? hex.length : i + 4),
  ];
  return ViewsLocalizations.of(context).viewsSeedLabel(groups.join(' '));
}

/// The name of a wallet: its label, or its chain.
String walletName(BuildContext context, ViewWallet wallet) {
  final l10n = ViewsLocalizations.of(context);
  final label = wallet.label?.trim();
  if (label != null && label.isNotEmpty) return label;
  if (wallet.isWatchOnly) return l10n.viewsWalletUnnamed;
  return wallet.isLiquid ? l10n.viewsWalletLiquid : l10n.viewsWalletBitcoin;
}

/// What a wallet is: watch-only, or the chain it lives on.
String walletKind(BuildContext context, ViewWallet wallet) {
  final l10n = ViewsLocalizations.of(context);
  if (wallet.isWatchOnly) return l10n.viewsWalletWatchOnly;
  return wallet.isLiquid
      ? l10n.viewsWalletLiquidNetwork
      : l10n.viewsWalletBitcoinNetwork;
}

/// "N wallets · M seeds", or "N wallets" without a seed.
String selectionSummary(BuildContext context, int wallets, int seeds) {
  final l10n = ViewsLocalizations.of(context);
  return seeds == 0
      ? l10n.viewsSummaryWallets(wallets)
      : l10n.viewsSummaryWalletsSeeds(wallets, seeds);
}
