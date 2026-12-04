import 'package:access/src/access_l10n.dart';
import 'package:access/src/presentation/bloc/pin_code_setting_bloc.dart';
import 'package:access/src/ui/pin_entry.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:bull_ui/bull_ui.dart';
import 'package:go_router/go_router.dart';

class ChoosePinCodeScreen extends StatelessWidget {
  const ChoosePinCodeScreen({super.key, required this.entry});

  /// The new PIN being typed, kept by the flow rather than the bloc.
  final PinEntry entry;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.bull.surface,
      resizeToAvoidBottomInset: true,
      appBar: AppBar(
        forceMaterialTransparency: true,
        automaticallyImplyLeading: false,
        flexibleSpace: BullTopBar(
          onBack: () => context.pop(),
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
                        context.loc.pinCodeCreateTitle,
                        textAlign: .center,
                        style: context.bullType.subtitle
                            .copyWith(fontWeight: FontWeight.w500)
                            .copyWith(color: context.bull.onSurface),
                        maxLines: 3,
                      ),
                      const Gap(16),
                      Text(
                        context.loc.pinCodeCreateDescription,
                        textAlign: .center,
                        style: context.bullType.body.copyWith(
                          color: context.bull.onSurface,
                        ),
                      ),
                      const Gap(30),
                      BlocSelector<
                        PinCodeSettingBloc,
                        PinCodeSettingState,
                        (int, int)
                      >(
                        selector: (state) =>
                            (state.minPinCodeLength, state.maxPinCodeLength),
                        builder: (context, lengths) {
                          final (min, max) = lengths;
                          return ListenableBuilder(
                            listenable: entry,
                            builder: (context, _) => BullPinDots(
                              showLabel: context.loc.pinCodeShowPin,
                              hint: context.loc.pinCodeLengthHint(min, max),
                              hideLabel: context.loc.pinCodeHidePin,
                              value: entry.digits,
                              obscure: entry.obscure,
                              semanticLabel: context.loc.pinCodeCreateTitle,
                              onToggleObscure: entry.toggleObscure,
                            ),
                          );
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
                onDigit: entry.add,
                onBackspace: entry.remove,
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
          child: _ConfirmButton(entry: entry),
        ),
      ),
    );
  }
}

class _ConfirmButton extends StatelessWidget {
  const _ConfirmButton({required this.entry});

  final PinEntry entry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: ListenableBuilder(
        listenable: entry,
        builder: (context, _) {
          final isValidPinCode = context
              .watch<PinCodeSettingBloc>()
              .state
              .isValidPinLength(entry.length);
          return BullButton.primary(
            label: context.loc.pinCodeContinue,
            textStyle: context.bullType.subtitle.copyWith(
              fontWeight: FontWeight.w700,
            ),
            onPressed: (!isValidPinCode)
                ? null
                : () {
                    if (isValidPinCode) {
                      context.read<PinCodeSettingBloc>().add(
                        const PinCodeSettingPinCodeChosen(),
                      );
                    }
                  },
          );
        },
      ),
    );
  }
}
