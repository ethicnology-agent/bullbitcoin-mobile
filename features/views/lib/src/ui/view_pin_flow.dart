import 'package:bull_ui/bull_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:secrets/storage.dart' show ViewId;

import '../../generated/l10n/views_localizations.dart';
import '../domain/views_failure.dart';
import '../presentation/views_cubit.dart';
import '../presentation/views_failure_l10n.dart';
import 'pin_entry.dart';

/// "Use a different PIN": the new PIN, typed twice, then the command. The
/// proposal is counted like an unlock; a refusal reads the same whatever its
/// reason and the flow starts again at the first entry. The PIN lives only
/// in the PIN steps until the command takes it.
final class ViewPinFlow extends StatefulWidget {
  final ViewId viewId;
  final String viewName;

  const ViewPinFlow({super.key, required this.viewId, required this.viewName});

  @override
  State<ViewPinFlow> createState() => _ViewPinFlowState();
}

final class _ViewPinFlowState extends State<ViewPinFlow> {
  String? _error;
  bool _busy = false;
  bool _done = false;

  Future<void> _submit(List<String> pins) async {
    final cubit = context.read<ViewsCubit>();
    setState(() {
      _busy = true;
      _error = null;
    });
    final ok = await cubit.setPin(widget.viewId, pin: pins.single);
    if (!mounted) return;
    if (ok) {
      setState(() => _done = true);
      return;
    }
    final failure = cubit.state.failure;
    // The refusal belongs to this flow; the detail behind it stays clean.
    cubit.dismissFailure();
    final l10n = ViewsLocalizations.of(context);
    setState(() {
      _busy = false;
      // No failure means another command was still running.
      _error = switch (failure) {
        final ViewsFailure failure => failure.toTranslated(context),
        null => l10n.viewsBusy,
      };
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    if (_done) {
      void close() => Navigator.of(context).pop();
      return BullSuccessScreen(
        title: l10n.viewsUseDifferentPin,
        headline: l10n.viewsPinChangedHeadline,
        message: Text(
          l10n.viewsPinChangedBody(widget.viewName),
          textAlign: TextAlign.center,
        ),
        onClose: close,
        actions: [BullButton.primary(label: l10n.viewsDone, onPressed: close)],
      );
    }
    return ChoosePinSteps(
      targets: [widget.viewName],
      busy: _busy,
      error: _error,
      onBack: () => Navigator.of(context).pop(),
      onDone: _submit,
    );
  }
}
