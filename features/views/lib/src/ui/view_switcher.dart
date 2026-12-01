import 'package:bull_ui/bull_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:secrets/storage.dart' show ViewId;

import '../../generated/l10n/views_localizations.dart';
import '../presentation/views_cubit.dart';
import '../presentation/views_failure_l10n.dart';
import '../presentation/views_state.dart';
import 'views_chrome.dart';

/// The view in use, as a button that opens the list of the views this session
/// opened. It draws nothing when only one view is open.
final class ViewSwitcher extends StatelessWidget {
  /// The colour of the label and icon; the text colour of the theme if null.
  final Color? color;

  const ViewSwitcher({super.key, this.color});

  @override
  Widget build(BuildContext context) => BlocBuilder<ViewsCubit, ViewsState>(
    builder: (context, state) {
      if (state.views.length < 2) return const SizedBox.shrink();
      final l10n = ViewsLocalizations.of(context);
      final current = state.views
          .where((view) => view.id == state.active)
          .map((view) => view.name)
          .firstOrNull;
      return Semantics(
        button: true,
        label: l10n.viewSwitchTitle,
        value: current,
        excludeSemantics: true,
        onTap: () => _open(context),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
          child: InkWell(
            onTap: () => _open(context),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: BullSpacing.sm),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      current ?? l10n.viewSwitchTitle,
                      overflow: TextOverflow.ellipsis,
                      style: context.bullType.body.copyWith(color: color),
                    ),
                  ),
                  Icon(Icons.expand_more, color: color),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  Future<void> _open(BuildContext context) {
    // A refusal from an earlier opening is not this sheet's.
    final cubit = context.read<ViewsCubit>()..dismissFailure();
    return BullBottomSheet.show<void>(
      context: context,
      child: BlocProvider.value(value: cubit, child: const _SwitchSheet()),
    );
  }
}

final class _SwitchSheet extends StatefulWidget {
  const _SwitchSheet();

  @override
  State<_SwitchSheet> createState() => _SwitchSheetState();
}

final class _SwitchSheetState extends State<_SwitchSheet> {
  /// A switch is running: the rows take no other tap until it answers.
  var _pending = false;

  @override
  Widget build(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    return BlocBuilder<ViewsCubit, ViewsState>(
      builder: (context, state) => Padding(
        padding: const EdgeInsets.all(BullSpacing.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              namesRoute: true,
              child: Text(l10n.viewSwitchTitle, style: context.bullType.title),
            ),
            const SizedBox(height: BullSpacing.sm),
            // Bounded and scrollable: many views, large text or landscape
            // never push a row out of reach.
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  if (state.failure case final failure?) ...[
                    BullAlertCard(title: failure.toTranslated(context)),
                    const SizedBox(height: BullSpacing.sm),
                  ],
                  for (final view in state.views)
                    Padding(
                      padding: const EdgeInsets.only(bottom: BullSpacing.xs),
                      child: Semantics(
                        button: true,
                        enabled: !_pending,
                        selected: view.id == state.active,
                        label: l10n.viewSwitchTo(view.name),
                        excludeSemantics: true,
                        onTap: _pending ? null : () => _activate(view.id),
                        child: BullBorderedTile(
                          onTap: _pending ? null : () => _activate(view.id),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 48),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    view.name,
                                    style: context.bullType.body,
                                  ),
                                ),
                                if (view.id == state.active)
                                  const ViewInUseBadge(),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Closes the sheet only once the switch succeeded and only while the
  /// sheet is still the current route: a refusal stays in the sheet, and a
  /// sheet dismissed meanwhile must not pop the route under it.
  Future<void> _activate(ViewId id) async {
    if (_pending) return;
    final route = ModalRoute.of(context);
    setState(() => _pending = true);
    final switched = await context.read<ViewsCubit>().activate(id);
    if (!mounted) return;
    setState(() => _pending = false);
    if (switched && route != null && route.isCurrent) {
      Navigator.of(context).pop();
    }
  }
}
