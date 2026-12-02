import 'package:access/src/access_l10n.dart';
import 'package:access/src/presentation/access_failure_l10n.dart';
import 'package:access/src/presentation/bloc/app_unlock_bloc.dart';
import 'package:access/src/locator.dart';
import 'package:access/src/ui/pin_entry.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:bull_ui/bull_ui.dart';
import 'package:go_router/go_router.dart';

class PinCodeUnlockScreen extends StatelessWidget {
  const PinCodeUnlockScreen({
    super.key,
    required VoidCallback onSuccess,
    this.canPop = false,
    // Keep the public constructor parameter distinct from the private field.
    // ignore: prefer_initializing_formals
  }) : _onSuccess = onSuccess;

  final VoidCallback _onSuccess;
  final bool canPop;

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) =>
          accessLocator<AppUnlockBloc>()..add(const AppUnlockStarted()),
      child: BlocListener<AppUnlockBloc, AppUnlockState>(
        listenWhen: (previous, current) =>
            previous.timeoutSeconds != current.timeoutSeconds ||
            previous.status != current.status,
        listener: (context, state) async {
          if (state.status == AppUnlockStatus.failure) {
            if (state.failure case final failure?) {
              BullSnackBar.show(
                context,
                message: failure.toTranslated(context),
              );
            }
          } else if (state.status == AppUnlockStatus.success) {
            _onSuccess();
          } else if (state.timeoutSeconds > 0) {
            await Future.delayed(const Duration(seconds: 1), () {
              if (context.mounted) {
                context.read<AppUnlockBloc>().add(
                  const AppUnlockCountdownTick(),
                );
              }
            });
          }
        },
        child: PinCodeUnlockInputScreen(canPop: canPop),
      ),
    );
  }
}

class PinCodeUnlockInputScreen extends StatefulWidget {
  const PinCodeUnlockInputScreen({super.key, this.canPop = false});

  final bool canPop;

  @override
  State<PinCodeUnlockInputScreen> createState() =>
      _PinCodeUnlockInputScreenState();
}

class _PinCodeUnlockInputScreenState extends State<PinCodeUnlockInputScreen> {
  // The PIN being typed lives here, not in the bloc's state.
  late final PinEntry _entry = PinEntry(
    maxLength: context.read<AppUnlockBloc>().state.maxPinCodeLength,
  );

  @override
  void dispose() {
    _entry
      ..clear()
      ..dispose();
    super.dispose();
  }

  void _digit(int digit) {
    final bloc = context.read<AppUnlockBloc>();
    if (!bloc.state.acceptsEntry) return;
    _entry.add(digit);
    bloc.add(const AppUnlockEntryEdited());
  }

  void _submit() {
    final bloc = context.read<AppUnlockBloc>();
    if (!bloc.state.canSubmit(_entry.length)) return;
    bloc.add(AppUnlockSubmitted(_entry.take()));
  }

  @override
  Widget build(BuildContext context) {
    final canPop = widget.canPop;
    return PopScope(
      canPop: canPop,
      child: Scaffold(
        backgroundColor: context.bull.surface,
        resizeToAvoidBottomInset: true,
        appBar: AppBar(
          forceMaterialTransparency: true,
          automaticallyImplyLeading: false,
          flexibleSpace: BullTopBar(
            onBack: canPop ? () => context.pop() : null,
            title: context.loc.appUnlockScreenTitle,
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    child: Column(
                      crossAxisAlignment: .stretch,
                      children: [
                        const Gap(30),
                        Text(
                          context.loc.appUnlockEnterPinMessage,
                          textAlign: .center,
                          style: context.bullType.subtitle
                              .copyWith(fontWeight: FontWeight.w500)
                              .copyWith(color: context.bull.onSurface),
                          maxLines: 3,
                        ),
                        const Gap(30),
                        ListenableBuilder(
                          listenable: _entry,
                          builder: (context, _) => BullPinDots(
                            showLabel: context.loc.pinCodeShowPin,
                            hideLabel: context.loc.pinCodeHidePin,
                            value: _entry.digits,
                            obscure: _entry.obscure,
                            semanticLabel: context.loc.appUnlockEnterPinMessage,
                            onToggleObscure: _entry.toggleObscure,
                          ),
                        ),
                        const Gap(2),
                        BlocSelector<
                          AppUnlockBloc,
                          AppUnlockState,
                          (bool, int)
                        >(
                          selector: (state) =>
                              (state.showError, state.timeoutSeconds),
                          builder: (context, data) {
                            final (showError, timeoutSeconds) = data;
                            // During a cooldown the countdown replaces the
                            // incorrect-PIN line: the last attempt was never
                            // verified, so calling it incorrect would leak
                            // nothing but confuse the user. No count is ever
                            // shown: it would tell how much of the budget
                            // shared by every PIN was spent.
                            if (timeoutSeconds > 0) {
                              return Text(
                                context.loc.appUnlockTryAgainIn(timeoutSeconds),
                                textAlign: .start,
                                style: context.bullType.caption.copyWith(
                                  color: context.bull.error,
                                ),
                              );
                            }
                            return showError
                                ? Text(
                                    context.loc.appUnlockIncorrectPin,
                                    textAlign: .start,
                                    style: context.bullType.caption.copyWith(
                                      color: context.bull.error,
                                    ),
                                  )
                                : const SizedBox.shrink();
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: BlocSelector<AppUnlockBloc, AppUnlockState, bool>(
                  selector: (state) => state.acceptsEntry,
                  builder: (context, padEnabled) {
                    return BullPinPad(
                      scrambleHint: context.loc.pinCodeScrambleKeypadHint,
                      enabled: padEnabled,
                      onDigit: _digit,
                      onBackspace: () {
                        if (context.read<AppUnlockBloc>().state.isVerifying) {
                          return;
                        }
                        _entry.remove();
                      },
                    );
                  },
                ),
              ),
              const Gap(32),
            ],
          ),
        ),
        bottomNavigationBar: SafeArea(
          child: AnimatedPadding(
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
            padding: EdgeInsets.only(
              left: 16,
              right: 16,
              bottom: MediaQuery.of(context).viewInsets.bottom + 10,
            ),
            child: ListenableBuilder(
              listenable: _entry,
              builder: (context, _) =>
                  BlocBuilder<AppUnlockBloc, AppUnlockState>(
                    buildWhen: (previous, current) =>
                        previous.acceptsEntry != current.acceptsEntry ||
                        previous.minPinCodeLength != current.minPinCodeLength ||
                        previous.maxPinCodeLength != current.maxPinCodeLength,
                    builder: (context, state) {
                      final canSubmit = state.canSubmit(_entry.length);
                      return BullButton.primary(
                        label: context.loc.appUnlockButton,
                        textStyle: context.bullType.subtitle.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                        onPressed: canSubmit ? _submit : null,
                      );
                    },
                  ),
            ),
          ),
        ),
      ),
    );
  }
}
