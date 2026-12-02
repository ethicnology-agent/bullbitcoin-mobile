import 'package:bull_ui/bull_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:secrets/storage.dart' show ViewSummary;

import '../../generated/l10n/views_localizations.dart';
import '../domain/entities/view_selection.dart';
import '../domain/entities/wallet_unit.dart';
import '../presentation/views_cubit.dart';
import '../presentation/views_state.dart';
import 'view_detail_screen.dart';
import 'views_chrome.dart';
import '../presentation/views_failure_l10n.dart';
import 'views_host.dart';
import 'wallet_row.dart';

/// Opens the creation of a view holding the selection, and completes once the
/// flow closes, whether or not it created one.
typedef OpenCreateView = Future<void> Function(
  BuildContext context,
  ViewSelection selection, {
  required ViewSummary source,
  required int openedViews,
});

/// Mirage: the views this session opened, then the wallets of the view in
/// use, grouped per seed, to select for a new view.
final class MirageScreen extends StatefulWidget {
  final VoidCallback onBack;
  final ViewsHost host;
  final OpenCreateView onCreate;

  const MirageScreen({
    super.key,
    required this.onBack,
    required this.host,
    required this.onCreate,
  });

  @override
  State<MirageScreen> createState() => _MirageScreenState();
}

final class _MirageScreenState extends State<MirageScreen> {
  /// Selected units, by [WalletUnit.key]: local to this screen until the
  /// creation flow takes them.
  final Set<String> _selected = {};

  void _toggle(String key) => setState(() {
    if (!_selected.remove(key)) _selected.add(key);
  });

  @override
  Widget build(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    return BullScaffold(
      appBar: viewsTopBar(l10n.viewsMirageTitle, onBack: widget.onBack),
      body: BlocBuilder<ViewsCubit, ViewsState>(
        builder: (context, state) {
          final active = state.activeView;
          final selection = ViewSelection(
            state.units.where((unit) => _selected.contains(unit.key)),
          );
          return Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(BullSpacing.md),
                  children: [
                    if (state.failure case final failure?) ...[
                      BullAlertCard(title: failure.toTranslated(context)),
                      const Gap(BullSpacing.sm),
                    ],
                    ViewsSectionTitle(
                      state.views.length > 1
                          ? l10n.viewsYourViews
                          : l10n.viewsYourView,
                    ),
                    const Gap(BullSpacing.xs),
                    for (final view in state.views) ...[
                      _ViewTile(
                        view: view,
                        active: view.id == state.active,
                        host: widget.host,
                      ),
                      const Gap(BullSpacing.xs),
                    ],
                    if (active != null) ...[
                      const Gap(BullSpacing.md),
                      ViewsSectionTitle(l10n.viewsNewView),
                      const Gap(BullSpacing.xxs),
                      Text(
                        l10n.viewsNewViewBody(active.name),
                        style: context.bullType.body.copyWith(
                          color: context.bull.textMuted,
                        ),
                      ),
                      const Gap(BullSpacing.sm),
                      for (final unit in state.units) ...[
                        _UnitHeader(
                          unit: unit,
                          unbacked:
                              unit is SeedUnit &&
                              state.unbacked.contains(unit.secret),
                        ),
                        for (final wallet in unit.wallets) ...[
                          SelectableWalletRow(
                            wallet: wallet,
                            host: widget.host,
                            siblings: unit.wallets.length - 1,
                            checked: _selected.contains(unit.key),
                            onToggle: () => _toggle(unit.key),
                          ),
                          const Gap(BullSpacing.xs),
                        ],
                        if (unit is SeedUnit)
                          for (final account in unit.linked) ...[
                            LinkedAccountRow(
                              account: account,
                              checked: _selected.contains(unit.key),
                              onToggle: () => _toggle(unit.key),
                            ),
                            const Gap(BullSpacing.xs),
                          ],
                        const Gap(BullSpacing.xxs),
                      ],
                      const Gap(BullSpacing.xs),
                      BullInfoCard(
                        title: l10n.viewsSharedTitle,
                        description: l10n.viewsSharedBody,
                        tagColor: context.bull.warning,
                        bgColor: context.bull.surface,
                      ),
                    ],
                  ],
                ),
              ),
              if (!selection.isEmpty)
                BullSelectionActionBar(
                  summary: selectionSummary(
                    context,
                    selection.walletCount,
                    selection.seedCount,
                  ),
                  actions: [
                    BullToolButton(
                      label: l10n.viewsClear,
                      icon: Icons.close,
                      onPressed: () => setState(_selected.clear),
                    ),
                    BullToolButton(
                      label: l10n.viewsCreateView,
                      icon: Icons.add,
                      primary: true,
                      disabled: active == null,
                      onPressed: () {
                        if (active == null) return;
                        _create(
                          selection,
                          source: active,
                          openedViews: state.views.length,
                        );
                      },
                    ),
                  ],
                ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _create(
    ViewSelection selection, {
    required ViewSummary source,
    required int openedViews,
  }) async {
    final cubit = context.read<ViewsCubit>();
    await widget.onCreate(
      context,
      selection,
      source: source,
      openedViews: openedViews,
    );
    if (!mounted) return;
    setState(_selected.clear);
    await cubit.refresh();
  }
}

final class _UnitHeader extends StatelessWidget {
  final WalletUnit unit;
  final bool unbacked;

  const _UnitHeader({required this.unit, required this.unbacked});

  @override
  Widget build(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    final label = switch (unit) {
      SeedUnit(:final secret) => seedLabel(context, secret),
      WatchOnlyUnit() => l10n.viewsWatchOnlyGroup,
    };
    return Padding(
      padding: const EdgeInsets.only(
        top: BullSpacing.xxs,
        bottom: BullSpacing.xs,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: context.bullType.label.copyWith(
                color: context.bull.textMuted,
              ),
            ),
          ),
          if (unbacked)
            BullBadge(
              label: l10n.viewsBackupNotTested,
              background: context.bull.warningContainer,
              foreground: context.bull.onSurface,
            ),
        ],
      ),
    );
  }
}

final class _ViewTile extends StatelessWidget {
  final ViewSummary view;
  final bool active;
  final ViewsHost host;

  const _ViewTile({
    required this.view,
    required this.active,
    required this.host,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    final colors = context.bull;
    final cubit = context.read<ViewsCubit>();
    void open() => Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BlocProvider.value(
          value: cubit,
          child: ViewDetailScreen(viewId: view.id, host: host),
        ),
      ),
    );
    return Semantics(
      container: true,
      button: true,
      selected: active,
      label: l10n.viewsTileLabel(
        view.name,
        view.isProtected ? l10n.viewsPinBadge : l10n.viewUnprotected,
      ),
      excludeSemantics: true,
      onTap: open,
      child: BullBorderedTile(
        onTap: open,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(view.name, style: context.bullType.body),
                    const Gap(BullSpacing.xxs),
                    Wrap(
                      spacing: BullSpacing.xs,
                      runSpacing: BullSpacing.xxs,
                      children: [
                        BullBadge(
                          label: view.isProtected
                              ? l10n.viewsPinBadge
                              : l10n.viewUnprotected,
                          background: colors.surfaceContainer,
                          foreground: colors.onSurface,
                        ),
                        if (active) const ViewInUseBadge(),
                      ],
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: colors.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}
