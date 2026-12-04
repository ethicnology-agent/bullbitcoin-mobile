import 'package:access/setup.dart';

import 'dart:ui' show Tristate, SemanticsAction;

import '../../test_theme.dart';

import 'package:access/src/presentation/bloc/pin_code_setting_bloc.dart';
import 'package:access/src/ui/screens/choose_pin_code_screen.dart';
import 'package:access/src/ui/screens/confirm_pin_code_screen.dart';
import 'package:access/src/ui/pin_entry.dart';
import 'package:bull_ui/bull_ui.dart'
    show BullButton, bullUiLocalizationsDelegate;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';

class _PinBloc extends Mock implements PinCodeSettingBloc {}

void main() {
  setUpAll(() => registerFallbackValue(const PinCodeSettingStarted()));
  for (final theme in [Brightness.light, Brightness.dark]) {
    for (final confirm in [false, true]) {
      for (final scenario in [
        (eligible: false, busy: false),
        (eligible: true, busy: false),
        if (confirm) (eligible: true, busy: true),
      ]) {
        final eligible = scenario.eligible;
        final enabled = eligible && !scenario.busy;
        testWidgets(
          'PIN action reflects eligibility (theme: $theme, confirm: $confirm, eligible: $eligible, busy: ${scenario.busy})',
          (tester) async {
            final semantics = tester.ensureSemantics();
            final bloc = _PinBloc();
            final state = PinCodeSettingState(
              isConfirming: scenario.busy,
              choosePinKeyboardNumbers: List.generate(10, (i) => i),
              confirmPinKeyboardNumbers: List.generate(10, (i) => i),
            );
            PinEntry typed() {
              final entry = PinEntry(maxLength: 8);
              if (eligible) {
                for (var i = 0; i < 6; i++) {
                  entry.add(0);
                }
              }
              return entry;
            }

            final chosen = typed();
            final confirmation = typed();
            when(() => bloc.state).thenReturn(state);
            when(() => bloc.stream).thenAnswer((_) => const Stream.empty());
            await tester.pumpWidget(
              MaterialApp(
                theme: accessTestTheme(theme),
                localizationsDelegates: const [
                  bullUiLocalizationsDelegate,
                  AccessLocalizations.delegate,
                  ...GlobalMaterialLocalizations.delegates,
                ],
                supportedLocales: AccessLocalizations.supportedLocales,
                home: BlocProvider<PinCodeSettingBloc>.value(
                  value: bloc,
                  child: confirm
                      ? ConfirmPinCodeScreen(
                          chosen: chosen,
                          confirmation: confirmation,
                        )
                      : ChoosePinCodeScreen(entry: chosen),
                ),
              ),
            );
            final button = tester.widget<BullButton>(find.byType(BullButton));
            expect(button.disabled, !enabled);
            final nodes = find.semantics.byPredicate(
              (node) =>
                  node.label == button.label && node.flagsCollection.isButton,
            );
            expect(nodes, findsOne);
            final node = nodes.evaluate().single;
            expect(
              node.getSemanticsData().hasAction(SemanticsAction.tap),
              enabled,
            );
            expect(
              node.flagsCollection.isEnabled,
              enabled ? Tristate.isTrue : Tristate.isFalse,
            );
            final tap = tester
                .widget<InkWell>(
                  find.descendant(
                    of: find.byType(BullButton),
                    matching: find.byType(InkWell),
                  ),
                )
                .onTap;
            expect(tap == null, !enabled);
            await tester.tap(find.byType(BullButton), warnIfMissed: false);
            if (confirm) {
              if (enabled) {
                final confirmed = verify(
                  () => bloc.add(
                    captureAny(that: isA<PinCodeSettingPinCodeConfirmed>()),
                  ),
                );
                confirmed.called(1);
                final event =
                    confirmed.captured.single as PinCodeSettingPinCodeConfirmed;
                expect(event.pin, '000000');
                expect(event.confirmation, '000000');
                expect(confirmation.length, 0, reason: 'handed over once');
              } else {
                verifyNever(
                  () => bloc.add(
                    any(that: isA<PinCodeSettingPinCodeConfirmed>()),
                  ),
                );
              }
            } else {
              if (enabled) {
                verify(() => bloc.add(const PinCodeSettingPinCodeChosen()))
                    .called(1);
              } else {
                verifyNever(
                  () => bloc.add(const PinCodeSettingPinCodeChosen()),
                );
              }
            }
            semantics.dispose();
          },
        );
      }
    }
  }
}
