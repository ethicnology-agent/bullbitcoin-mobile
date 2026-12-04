import 'package:access/src/access_l10n.dart';
import 'package:access/src/presentation/bloc/pin_code_setting_bloc.dart';
import 'package:access/src/ui/pin_entry.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:bull_ui/bull_ui.dart';

class ConfirmPinCodeScreen extends StatelessWidget {
  const ConfirmPinCodeScreen({
    super.key,
    required this.chosen,
    required this.confirmation,
  });

  /// The new PIN chosen on the previous screen and its confirmation being
  /// typed, kept by the flow rather than the bloc.
  final PinEntry chosen;
  final PinEntry confirmation;

  @override
  Widget build(BuildContext context) {
    void backHandler() {
      context.read<PinCodeSettingBloc>().add(const PinCodeSettingStarted());
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        backHandler();
      },
      child: Scaffold(
        backgroundColor: context.bull.surface,
        resizeToAvoidBottomInset: true,
        appBar: AppBar(
          forceMaterialTransparency: true,
          automaticallyImplyLeading: false,
          flexibleSpace: BullTopBar(
            onBack: backHandler,
            title: context.loc.pinCodeAuthentication,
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
                          context.loc.pinCodeConfirmTitle,
                          textAlign: .center,
                          style: context.bullType.subtitle
                              .copyWith(fontWeight: FontWeight.w500)
                              .copyWith(color: context.bull.onSurface),
                          maxLines: 3,
                        ),
                        const Gap(30),
                        ListenableBuilder(
                          listenable: confirmation,
                          builder: (context, _) => BullPinDots(
                            showLabel: context.loc.pinCodeShowPin,
                            hideLabel: context.loc.pinCodeHidePin,
                            value: confirmation.digits,
                            obscure: confirmation.obscure,
                            semanticLabel: context.loc.pinCodeConfirmTitle,
                            onToggleObscure: confirmation.toggleObscure,
                          ),
                        ),
                        const Gap(2),
                        BlocSelector<
                          PinCodeSettingBloc,
                          PinCodeSettingState,
                          bool
                        >(
                          selector: (state) => state.showConfirmationError,
                          builder: (context, showError) {
                            return showError
                                ? Text(
                                    context.loc.pinCodeMismatchError,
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
                child: BullPinPad(
                  scrambleHint: context.loc.pinCodeScrambleKeypadHint,
                  onDigit: (digit) {
                    confirmation.add(digit);
                    context.read<PinCodeSettingBloc>().add(
                      const PinCodeSettingConfirmationEdited(),
                    );
                  },
                  onBackspace: confirmation.remove,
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
            child: _ConfirmButton(chosen: chosen, confirmation: confirmation),
          ),
        ),
      ),
    );
  }
}

class _ConfirmButton extends StatelessWidget {
  const _ConfirmButton({required this.chosen, required this.confirmation});

  final PinEntry chosen;
  final PinEntry confirmation;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: ListenableBuilder(
        listenable: confirmation,
        builder: (context, _) {
          final canConfirm = context
              .watch<PinCodeSettingBloc>()
              .state
              .canConfirm(confirmation.length);
          return BullButton.primary(
            label: context.loc.pinCodeConfirm,
            textStyle: context.bullType.subtitle.copyWith(
              fontWeight: FontWeight.w700,
            ),
            onPressed: (!canConfirm)
                ? null
                : () {
                    if (canConfirm) {
                      // Handed over once; a mismatch asks for the
                      // confirmation again.
                      context.read<PinCodeSettingBloc>().add(
                        PinCodeSettingPinCodeConfirmed(
                          pin: chosen.digits,
                          confirmation: confirmation.take(),
                        ),
                      );
                    }
                  },
          );
        },
      ),
    );
  }
}
