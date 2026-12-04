import 'dart:async';

import 'package:bull_ui/bull_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:secrets/storage.dart' show ViewId, ViewSummary;

import '../../generated/l10n/views_localizations.dart';
import '../domain/entities/wallet_unit.dart';
import '../presentation/views_cubit.dart';
import '../presentation/views_failure_l10n.dart';
import '../presentation/views_state.dart';
import 'view_pin_flow.dart';
import 'views_chrome.dart';
import 'views_host.dart';
import 'wallet_row.dart';

/// One opened view: use it, give it a different PIN, rename it, its
/// background sync, its wallets, and its deletion.
///
/// The inventory tells this session which views it opened and the wallets of
/// the view in use only; the wallets of another view and the views that share
/// its PIN are not published, so the screen says so instead of guessing.
final class ViewDetailScreen extends StatefulWidget {
  final ViewId viewId;
  final ViewsHost host;

  const ViewDetailScreen({super.key, required this.viewId, required this.host});

  @override
  State<ViewDetailScreen> createState() => _ViewDetailScreenState();
}

/// A refusal belongs to the visit that caused it: the detail starts and
/// leaves without one, so returning never shows a stale message.
final class _ViewDetailScreenState extends State<ViewDetailScreen> {
  late final ViewsCubit _cubit = context.read<ViewsCubit>();

  @override
  void initState() {
    super.initState();
    scheduleMicrotask(_clear);
  }

  @override
  void dispose() {
    scheduleMicrotask(_clear);
    super.dispose();
  }

  /// Outside the build and teardown phases, which may not change state.
  void _clear() {
    if (!_cubit.isClosed) _cubit.dismissFailure();
  }

  @override
  Widget build(BuildContext context) => BlocBuilder<ViewsCubit, ViewsState>(
    builder: (context, state) {
      final view = state.view(widget.viewId);
      if (view == null) return const SizedBox.shrink();
      return _Detail(view: view, state: state, host: widget.host);
    },
  );
}

final class _Detail extends StatelessWidget {
  final ViewSummary view;
  final ViewsState state;
  final ViewsHost host;

  const _Detail({required this.view, required this.state, required this.host});

  @override
  Widget build(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    final type = context.bullType;
    final colors = context.bull;
    final cubit = context.read<ViewsCubit>();
    final inUse = view.id == state.active;
    return BullScaffold(
      appBar: viewsTopBar(view.name, onBack: () => Navigator.of(context).pop()),
      body: ListView(
        padding: const EdgeInsets.all(BullSpacing.md),
        children: [
          if (state.failure case final failure?) ...[
            BullAlertCard(title: failure.toTranslated(context)),
            const Gap(BullSpacing.sm),
          ],
          if (!inUse) ...[
            BullButton.primary(
              label: l10n.viewsUseThisView,
              onPressed: state.busy
                  ? null
                  : () async {
                      final navigator = Navigator.of(context);
                      final route = ModalRoute.of(context);
                      final switched = await cubit.activate(view.id);
                      // Left meanwhile: never pop the screen under it.
                      if (switched && route != null && route.isCurrent) {
                        navigator.pop();
                      }
                    },
            ),
            const Gap(BullSpacing.sm),
          ],
          BullBorderedTile(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.viewsPinBadge, style: type.body),
                const Gap(BullSpacing.xxs),
                Text(
                  view.isProtected
                      ? l10n.viewsDetailPinProtected
                      : l10n.viewsDetailPinNone,
                  style: type.caption.copyWith(color: colors.textMuted),
                ),
              ],
            ),
          ),
          if (view.isProtected)
            BullSettingsEntryItem(
              icon: Icons.pin_outlined,
              title: l10n.viewsUseDifferentPin,
              subtitle: l10n.viewsUseDifferentPinSubtitle,
              onTap: state.busy
                  ? null
                  : () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => BlocProvider.value(
                          value: cubit,
                          child: ViewPinFlow(
                            viewId: view.id,
                            viewName: view.name,
                          ),
                        ),
                      ),
                    ),
            ),
          BullSettingsEntryItem(
            icon: Icons.edit_outlined,
            title: l10n.viewRename,
            trailing: Text(
              view.name,
              style: type.caption.copyWith(color: colors.textMuted),
            ),
            onTap: state.busy ? null : () => _rename(context),
          ),
          const Gap(BullSpacing.xs),
          if (inUse)
            MergeSemantics(
              child: BullBorderedTile(
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(l10n.viewBackgroundTitle, style: type.body),
                          const Gap(BullSpacing.xxs),
                          Text(
                            l10n.viewsBackgroundWarning,
                            style: type.caption.copyWith(
                              color: colors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    BullSwitch(
                      value: view.backgroundEnabled,
                      onChanged: state.busy
                          ? null
                          : (value) => unawaited(cubit.setBackground(value)),
                    ),
                  ],
                ),
              ),
            ),
          const Gap(BullSpacing.md),
          ViewsSectionTitle(l10n.viewsWallets),
          const Gap(BullSpacing.xs),
          if (inUse) ...[
            if (state.readFailure case final failure?)
              BullAlertCard(title: failure.toTranslated(context)),
            for (final unit in state.units ?? const <WalletUnit>[])
              for (final wallet in unit.wallets) ...[
                WalletRow(wallet: wallet, host: host),
                const Gap(BullSpacing.xs),
              ],
          ] else
            Text(
              l10n.viewsWalletsOfOtherView,
              style: type.caption.copyWith(color: colors.textMuted),
            ),
          // The view in use cannot be deleted: switch first.
          if (!inUse) ...[
            const Gap(BullSpacing.md),
            BullButton.secondary(
              label: l10n.viewsDeleteThisView,
              onPressed: state.busy ? null : () => _delete(context),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _rename(BuildContext context) async {
    final cubit = context.read<ViewsCubit>();
    final name = await BullBottomSheet.show<String>(
      context: context,
      avoidKeyboard: true,
      child: _RenameSheet(initial: view.name),
    );
    if (name == null || name.trim().isEmpty) return;
    await cubit.rename(view.id, name);
  }

  Future<void> _delete(BuildContext context) async {
    final cubit = context.read<ViewsCubit>();
    final navigator = Navigator.of(context);
    final confirmed = await BullBottomSheet.show<bool>(
      context: context,
      child: _DeleteSheet(name: view.name),
    );
    if (confirmed != true || !context.mounted) return;
    final route = ModalRoute.of(context);
    if (await cubit.delete(view.id)) {
      // Left meanwhile: never pop the screen under it.
      if (route != null && route.isCurrent) navigator.pop();
      return;
    }
    final failure = cubit.state.failure;
    if (failure == null || !context.mounted) return;
    cubit.dismissFailure();
    await BullBottomSheet.show<void>(
      context: context,
      child: _RefusalSheet(message: failure.toTranslated(context)),
    );
  }
}

final class _RenameSheet extends StatefulWidget {
  final String initial;

  const _RenameSheet({required this.initial});

  @override
  State<_RenameSheet> createState() => _RenameSheetState();
}

final class _RenameSheetState extends State<_RenameSheet> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.all(BullSpacing.md),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            namesRoute: true,
            child: Text(l10n.viewRenameTitle, style: context.bullType.title),
          ),
          const Gap(BullSpacing.sm),
          BullLabeledTextInput(
            label: l10n.viewsNameLabel,
            value: _controller.text,
            controller: _controller,
            onChanged: (_) {},
          ),
          const Gap(BullSpacing.sm),
          BullButton.primary(
            label: l10n.viewRename,
            onPressed: () => Navigator.of(context).pop(_controller.text),
          ),
          const Gap(BullSpacing.xs),
          BullButton.secondary(
            label: l10n.viewsCancel,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }
}

final class _DeleteSheet extends StatelessWidget {
  final String name;

  const _DeleteSheet({required this.name});

  @override
  Widget build(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.all(BullSpacing.md),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            namesRoute: true,
            child: Text(
              l10n.viewsDeleteConfirm(name),
              style: context.bullType.body,
            ),
          ),
          const Gap(BullSpacing.sm),
          BullButton.primary(
            label: l10n.viewDelete,
            onPressed: () => Navigator.of(context).pop(true),
          ),
          const Gap(BullSpacing.xs),
          BullButton.secondary(
            label: l10n.viewsCancel,
            onPressed: () => Navigator.of(context).pop(false),
          ),
        ],
      ),
    );
  }
}

final class _RefusalSheet extends StatelessWidget {
  final String message;

  const _RefusalSheet({required this.message});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(BullSpacing.md),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(namesRoute: true, child: BullAlertCard(title: message)),
        const Gap(BullSpacing.sm),
        BullButton.primary(
          label: ViewsLocalizations.of(context).viewsOk,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    ),
  );
}
