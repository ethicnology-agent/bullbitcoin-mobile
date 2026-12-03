import 'dart:async';

import 'package:bull_ui/bull_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:secrets/storage.dart' show ViewSummary;

import '../../generated/l10n/views_localizations.dart';
import '../domain/entities/view_pin_plan.dart';
import '../domain/entities/view_selection.dart';
import '../domain/views_failure.dart';
import '../presentation/create_view_cubit.dart';
import '../presentation/create_view_state.dart';
import '../presentation/views_failure_l10n.dart';
import 'backup_check_screen.dart';
import 'pin_entry.dart';
import 'views_chrome.dart';
import 'views_host.dart';

/// The creation of a view, from its name to the view ready. It owns its
/// cubit, and the PINs it asks go straight from the PIN steps to the
/// command; this route keeps none of them.
final class CreateViewFlow extends StatefulWidget {
  final ViewSelection selection;

  /// The name of the view in use, which the copy refers to.
  final String sourceName;

  /// How many views the session opened, for the label of the first PIN.
  final int openedViews;
  final ViewsHost host;
  final CreateViewCubit Function() createCubit;

  const CreateViewFlow({
    super.key,
    required this.selection,
    required this.sourceName,
    required this.openedViews,
    required this.host,
    required this.createCubit,
  });

  @override
  State<CreateViewFlow> createState() => _CreateViewFlowState();
}

final class _CreateViewFlowState extends State<CreateViewFlow> {
  late final CreateViewCubit _cubit = widget.createCubit();
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    unawaited(_cubit.close());
    super.dispose();
  }

  void _back() {
    if (_cubit.back()) return;
    Navigator.of(context).pop();
  }

  Future<void> _testBackup() async {
    final backUp = widget.host.onBackUp;
    if (backUp == null) return;
    await backUp(context);
    if (mounted) await _cubit.recheckBackups();
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider.value(
      value: _cubit,
      child: BlocBuilder<CreateViewCubit, CreateViewState>(
        builder: (context, state) => PopScope(
          canPop:
              state.step == CreateViewStep.form ||
              state.step == CreateViewStep.done,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _back();
          },
          child: _step(context, state),
        ),
      ),
    );
  }

  Widget _step(BuildContext context, CreateViewState state) {
    switch (state.step) {
      case CreateViewStep.form:
        return _CreateViewForm(
          state: state,
          name: _name,
          selection: widget.selection,
          sourceName: widget.sourceName,
          onBack: _back,
        );
      case CreateViewStep.backup:
        return BackupCheckScreen(
          missing: state.missing,
          everyView: state.plan.protectsEveryView,
          busy: state.busy,
          onBack: _back,
          onTestBackup: widget.host.onBackUp == null ? null : _testBackup,
          onContinue: () => unawaited(_cubit.continueAfterBackup()),
          onRetry: () => unawaited(_cubit.recheckBackups()),
          error: switch (state.failure) {
            final ViewsFailure failure => failure.toTranslated(context),
            null => null,
          },
        );
      case CreateViewStep.newPins:
        return ChoosePinSteps(
          targets: _targets(state.plan, state.name),
          busy: state.busy,
          error: switch (state.failure) {
            final ViewsFailure failure => failure.toTranslated(context),
            null => null,
          },
          onBack: _back,
          // The PINs pass through as the command's argument, kept nowhere.
          onDone: (pins) => unawaited(_cubit.submit(pins: pins)),
        );
      case CreateViewStep.done:
        return _Ready(
          view: state.created,
          wallets: widget.selection.walletCount,
          separate: state.plan.separate,
        );
    }
  }

  /// The label of each PIN, in the order the plan asks them: null names
  /// every view.
  List<String?> _targets(ViewPinPlan plan, String name) => [
    for (final target in plan.pinTargets)
      switch (target) {
        PinTarget.existingViews =>
          plan == ViewPinPlan.split && widget.openedViews == 1
              ? widget.sourceName
              : null,
        PinTarget.newView => name,
      },
  ];
}

final class _CreateViewForm extends StatefulWidget {
  final CreateViewState state;
  final TextEditingController name;
  final ViewSelection selection;
  final String sourceName;
  final VoidCallback onBack;

  const _CreateViewForm({
    required this.state,
    required this.name,
    required this.selection,
    required this.sourceName,
    required this.onBack,
  });

  @override
  State<_CreateViewForm> createState() => _CreateViewFormState();
}

final class _CreateViewFormState extends State<_CreateViewForm> {
  @override
  Widget build(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    final type = context.bullType;
    final colors = context.bull;
    final state = widget.state;
    final cubit = context.read<CreateViewCubit>();
    final plan = state.plan;
    final selection = widget.selection;
    final names = [
      for (final unit in selection.units)
        for (final wallet in unit.wallets) walletName(context, wallet),
    ];
    return BullScaffold(
      appBar: viewsTopBar(l10n.viewsNewView, onBack: widget.onBack),
      body: ListView(
        padding: const EdgeInsets.all(BullSpacing.md),
        children: [
          if (state.failure case final failure?) ...[
            BullAlertCard(title: failure.toTranslated(context)),
            const Gap(BullSpacing.sm),
          ],
          BullLabeledTextInput(
            label: l10n.viewsNameLabel,
            hint: l10n.viewsNameHint,
            value: widget.name.text,
            controller: widget.name,
            onChanged: (_) => setState(() {}),
          ),
          const Gap(BullSpacing.sm),
          BullBorderedTile(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  selectionSummary(
                    context,
                    selection.walletCount,
                    selection.seedCount,
                  ),
                  style: type.body,
                ),
                const Gap(BullSpacing.xxs),
                Text(
                  names.join(', '),
                  style: type.caption.copyWith(color: colors.textMuted),
                ),
              ],
            ),
          ),
          const Gap(BullSpacing.lg),
          if (!state.protectedNow)
            MergeSemantics(
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(l10n.viewsProtectWithPin, style: type.body),
                    ),
                    BullSwitch(
                      value: state.protect,
                      onChanged: state.busy ? null : cubit.setProtect,
                    ),
                  ],
                ),
              ),
            )
          else
            Text(l10n.viewsPinBadge, style: type.body),
          const Gap(BullSpacing.xxs),
          Text(switch (plan) {
            ViewPinPlan.none => l10n.viewsPinNoneBody,
            ViewPinPlan.split || ViewPinPlan.own => l10n.viewsPinDifferentBody,
            ViewPinPlan.inherit => l10n.viewsPinInheritBody(widget.sourceName),
            ViewPinPlan.everyView => l10n.viewsPinEveryViewBody(
              widget.sourceName,
            ),
          }, style: type.caption.copyWith(color: colors.textMuted)),
          if (state.pinOn) ...[
            const Gap(BullSpacing.xxs),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: state.busy
                    ? null
                    : () => cubit.setDifferent(!state.different),
                child: Text(
                  state.different
                      ? l10n.viewsUseSamePin
                      : l10n.viewsUseDifferentPin,
                ),
              ),
            ),
          ],
          if (state.different) ...[
            const Gap(BullSpacing.xxs),
            BullInfoCard(
              title: l10n.viewsDecoyTitle,
              description: l10n.viewsDecoyBody,
              tagColor: colors.info,
              bgColor: colors.surface,
            ),
          ],
          const Gap(BullSpacing.lg),
          BullButton.primary(
            label: plan.newPins > 0 ? l10n.viewsContinue : l10n.viewsCreateView,
            onPressed: state.busy || widget.name.text.trim().isEmpty
                ? null
                : () => unawaited(cubit.proceed(widget.name.text)),
          ),
        ],
      ),
    );
  }
}

final class _Ready extends StatelessWidget {
  final ViewSummary? view;
  final int wallets;

  /// Whether the view opens with a PIN of its own.
  final bool separate;

  const _Ready({
    required this.view,
    required this.wallets,
    required this.separate,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    void close() => Navigator.of(context).pop();
    return BullSuccessScreen(
      title: l10n.viewsMirageTitle,
      headline: l10n.viewsReadyHeadline(view?.name ?? ''),
      message: Text(
        separate
            ? l10n.viewsReadyOwnPin(wallets)
            : l10n.viewsReadySharedPin(wallets),
        textAlign: TextAlign.center,
      ),
      onClose: close,
      actions: [BullButton.primary(label: l10n.viewsDone, onPressed: close)],
    );
  }
}
