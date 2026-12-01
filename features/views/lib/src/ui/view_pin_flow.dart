import 'package:bull_ui/bull_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:secrets/storage.dart' show ViewId;

import '../../generated/l10n/views_localizations.dart';
import '../domain/views_failure.dart';
import '../presentation/views_cubit.dart';
import 'pin_entry.dart';
import '../presentation/views_failure_l10n.dart';

/// The command that proves the current PIN and gives a view a different one.
/// It closes over the cubit and the flow's private PIN fields: a screen can
/// run it, never choose who receives the PINs, and no member returns them.
final class _ViewPinCommands {
  final ViewsCubit _cubit;
  final ViewId _view;
  final String? Function() _currentPin;
  final String? Function() _pin;

  const _ViewPinCommands(this._cubit, this._view, this._currentPin, this._pin);

  Future<bool> setPin() async {
    final currentPin = _currentPin();
    final pin = _pin();
    if (currentPin == null || pin == null) return false;
    return _cubit.setPin(_view, pin: pin, currentPin: currentPin);
  }
}

/// "Use a different PIN": the PIN of the view in use first, then the new PIN
/// twice. The PINs live only in this route's state.
///
/// The inventory verifies the current PIN, counted like an unlock, only with
/// the command itself: a verification on its own would be `authenticate`,
/// which counts a second time and can open the views of another credential.
/// So a refused current PIN is known only after the new PIN, and the flow
/// then starts again cleanly at the current-PIN step.
final class ViewPinFlow extends StatefulWidget {
  final ViewId viewId;
  final String viewName;

  const ViewPinFlow({super.key, required this.viewId, required this.viewName});

  @override
  State<ViewPinFlow> createState() => _ViewPinFlowState();
}

final class _ViewPinFlowState extends State<ViewPinFlow> {
  late final _commands = _ViewPinCommands(
    context.read<ViewsCubit>(),
    widget.viewId,
    () => _currentPin,
    () => _pin,
  );
  String? _currentPin;
  String? _pin;
  String? _error;
  bool _busy = false;
  bool _done = false;

  @override
  void dispose() {
    _forget();
    super.dispose();
  }

  void _forget() {
    _currentPin = null;
    _pin = null;
  }

  Future<void> _submit(List<String> pins) async {
    _pin = pins.single;
    setState(() => _busy = true);
    final ok = await _commands.setPin();
    _forget();
    if (!mounted) return;
    if (ok) {
      setState(() => _done = true);
      return;
    }
    final cubit = context.read<ViewsCubit>();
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
    if (_currentPin == null) {
      return PinEntryScreen(
        key: const ValueKey('current-pin'),
        title: l10n.viewsCurrentPinTitle,
        prompt: l10n.viewsCurrentPinPrompt,
        button: l10n.viewsContinue,
        error: _error,
        onBack: () => Navigator.of(context).pop(),
        onSubmit: (pin) => setState(() {
          _currentPin = pin;
          _error = null;
        }),
      );
    }
    return ChoosePinSteps(
      targets: [widget.viewName],
      busy: _busy,
      onBack: () => setState(_forget),
      onDone: _submit,
    );
  }
}
