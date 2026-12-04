import 'dart:async';

import 'package:bull_ui/bull_ui.dart';
import 'package:screen_privacy/screen_privacy.dart';
import 'package:secrets/storage.dart' show PinLength;

import '../../generated/l10n/views_localizations.dart';
import 'views_chrome.dart';

/// One new PIN typed on the pad, of [PinLength.newMinimum] to
/// [PinLength.maximum] digits. The digits live in this widget only until
/// [onSubmit] receives them; the field is then emptied, and also when the app
/// leaves the foreground.
///
/// Screen capture is blocked while the screen is mounted, and the pad is drawn
/// only once that protection is confirmed (`BullScreenPrivacyGate`), so a
/// revealed PIN never reaches a screenshot or a recording. The dots keep the
/// digits out of the semantics tree.
final class PinEntryScreen extends StatefulWidget {
  final String title;
  final String prompt;
  final String button;
  final String? error;
  final Widget? top;
  final bool busy;
  final VoidCallback onBack;
  final ValueChanged<String> onSubmit;

  const PinEntryScreen({
    super.key,
    required this.title,
    required this.prompt,
    required this.button,
    required this.onBack,
    required this.onSubmit,
    this.error,
    this.top,
    this.busy = false,
  });

  @override
  State<PinEntryScreen> createState() => _PinEntryScreenState();
}

final class _PinEntryScreenState extends State<PinEntryScreen>
    with PrivacyScreen {
  String _value = '';
  bool _obscure = true;
  late Future<bool> _protection;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _protection = enableScreenPrivacy();
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state == AppLifecycleState.resumed) {
          _retryPrivacy();
        } else if (state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden) {
          if (mounted) {
            setState(() {
              _value = '';
              _obscure = true;
            });
          }
        }
      },
    );
  }

  void _retryPrivacy() {
    if (!mounted) return;
    setState(() => _protection = enableScreenPrivacy());
  }

  @override
  void dispose() {
    _value = '';
    _lifecycle.dispose();
    unawaited(disableScreenPrivacy());
    super.dispose();
  }

  void _submit() {
    final pin = _value;
    setState(() => _value = '');
    widget.onSubmit(pin);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    final type = context.bullType;
    final error = widget.error;
    return BullScaffold(
      appBar: viewsTopBar(widget.title, onBack: widget.onBack),
      body: SafeArea(
        child: BullScreenPrivacyGate(
          protection: _protection,
          protectionGranted: screenPrivacyPermitted,
          protectionChanges: screenPrivacyChanges,
          unavailableMessage: l10n.viewsPrivacyUnavailable,
          retryLabel: l10n.viewsRetry,
          onRetry: _retryPrivacy,
          unavailableBuilder: (context) => Padding(
            padding: const EdgeInsets.all(BullSpacing.md),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  l10n.viewsPrivacyUnavailable,
                  textAlign: TextAlign.center,
                  style: type.body.copyWith(color: context.bull.error),
                ),
                const Gap(BullSpacing.md),
                BullButton.secondary(
                  label: l10n.viewsRetry,
                  onPressed: _retryPrivacy,
                ),
              ],
            ),
          ),
          builder: (context) => Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: BullSpacing.md,
                  ),
                  child: Column(
                    children: [
                      if (widget.top case final top?) ...[
                        const Gap(BullSpacing.xs),
                        top,
                      ],
                      const Gap(BullSpacing.lg),
                      Text(
                        widget.prompt,
                        style: type.body,
                        textAlign: TextAlign.center,
                      ),
                      const Gap(BullSpacing.lg),
                      BullPinDots(
                        value: _value,
                        obscure: _obscure,
                        onToggleObscure: () =>
                            setState(() => _obscure = !_obscure),
                        showLabel: l10n.viewsPinShow,
                        hideLabel: l10n.viewsPinHide,
                        semanticLabel: widget.prompt,
                        hint: l10n.viewsPinLengthHint(
                          PinLength.newMinimum,
                          PinLength.maximum,
                        ),
                      ),
                      const Gap(BullSpacing.xs),
                      if (error != null)
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            error,
                            textAlign: TextAlign.center,
                            style: type.caption.copyWith(
                              color: context.bull.error,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              BullPinPad(
                scrambleHint: l10n.viewsPinScramble,
                enabled: !widget.busy,
                onDigit: (digit) {
                  if (_value.length < PinLength.maximum) {
                    setState(() => _value = '$_value$digit');
                  }
                },
                onBackspace: () {
                  if (_value.isNotEmpty) {
                    setState(
                      () => _value = _value.substring(0, _value.length - 1),
                    );
                  }
                },
              ),
              Padding(
                padding: const EdgeInsets.all(BullSpacing.md),
                child: BullButton.primary(
                  label: widget.button,
                  onPressed: widget.busy || _value.length < PinLength.newMinimum
                      ? null
                      : _submit,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Chooses one PIN per target, each typed twice. Whether another view already
/// uses the PIN is never told: the views then share it, and any refusal reads
/// the same.
final class ChoosePinSteps extends StatefulWidget {
  /// Who each PIN is for, in order; null means every view.
  final List<String?> targets;
  final bool busy;
  final String? error;
  final VoidCallback onBack;

  /// Receives the PINs in the order of [targets]; it must not keep them
  /// beyond the command it runs.
  final ValueChanged<List<String>> onDone;

  const ChoosePinSteps({
    super.key,
    required this.targets,
    required this.onBack,
    required this.onDone,
    this.busy = false,
    this.error,
  });

  @override
  State<ChoosePinSteps> createState() => _ChoosePinStepsState();
}

final class _ChoosePinStepsState extends State<ChoosePinSteps> {
  final List<String> _pins = [];
  String? _first;
  String? _mismatch;

  @override
  void dispose() {
    _pins.clear();
    _first = null;
    super.dispose();
  }

  void _back() {
    if (_first != null) {
      setState(() => _first = null);
    } else if (_pins.isNotEmpty) {
      setState(() => _pins.removeLast());
    } else {
      widget.onBack();
    }
  }

  void _submit(String pin, String mismatch) {
    final first = _first;
    if (first == null) {
      setState(() {
        _first = pin;
        _mismatch = null;
      });
      return;
    }
    if (pin != first) {
      setState(() {
        _first = null;
        _mismatch = mismatch;
      });
      return;
    }
    _first = null;
    _pins.add(pin);
    if (_pins.length < widget.targets.length) {
      setState(() {});
      return;
    }
    final pins = List<String>.of(_pins);
    setState(_pins.clear);
    widget.onDone(pins);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    final total = widget.targets.length;
    final step = _pins.length < total ? _pins.length : total - 1;
    final target = widget.targets[step];
    final confirming = _first != null;
    final labels = [
      for (final target in widget.targets) target ?? l10n.viewsPinEveryViewStep,
    ];
    return PinEntryScreen(
      key: ValueKey('pin-$step-$confirming'),
      title: confirming ? l10n.viewsPinConfirmTitle : l10n.viewsPinChooseTitle,
      prompt: confirming
          ? l10n.viewsPinConfirmPrompt
          : target == null
          ? l10n.viewsPinChooseEveryView
          : l10n.viewsPinChooseFor(target),
      button: confirming ? l10n.viewsPinConfirm : l10n.viewsContinue,
      error: _mismatch ?? (confirming ? null : widget.error),
      busy: widget.busy,
      top: total > 1
          ? BullStepBar(
              labels: labels,
              currentStep: step,
              semanticLabel: (index, label) =>
                  l10n.viewsPinStep(index + 1, total, label),
            )
          : null,
      onBack: _back,
      onSubmit: (pin) => _submit(pin, l10n.viewsPinMismatch),
    );
  }
}
