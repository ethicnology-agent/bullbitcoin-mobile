import 'package:access/setup.dart';
import 'package:access/src/presentation/bloc/app_unlock_bloc.dart';
import 'package:access/src/ui/pin_code_unlock_screen.dart';
import 'package:bull_ui/bull_ui.dart' show bullUiLocalizationsDelegate;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';

import '../test_theme.dart';

class _UnlockBloc extends Mock implements AppUnlockBloc {}

/// The unlock screen never tells how many attempts were spent: a count would
/// say how far the budget went, including for PINs of views not opened here.
void main() {
  Future<AccessLocalizations> pump(
    WidgetTester tester,
    AppUnlockState state,
  ) async {
    final bloc = _UnlockBloc();
    when(() => bloc.state).thenReturn(state);
    when(() => bloc.stream).thenAnswer((_) => const Stream.empty());
    await tester.pumpWidget(
      MaterialApp(
        theme: accessTestTheme(Brightness.light),
        localizationsDelegates: const [
          bullUiLocalizationsDelegate,
          AccessLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AccessLocalizations.supportedLocales,
        home: BlocProvider<AppUnlockBloc>.value(
          value: bloc,
          child: const PinCodeUnlockInputScreen(),
        ),
      ),
    );
    return AccessLocalizations.of(
      tester.element(find.byType(PinCodeUnlockInputScreen)),
    );
  }

  testWidgets('a wrong PIN is reported without a count', (tester) async {
    final loc = await pump(
      tester,
      AppUnlockState(
        keyboardNumbers: List.generate(10, (i) => i),
        showError: true,
      ),
    );
    expect(find.text(loc.appUnlockIncorrectPin), findsOneWidget);
    // Keypad keys are single digits; no other text carries a number.
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            (widget.data ?? '').length > 1 &&
            RegExp(r'\d').hasMatch(widget.data ?? ''),
      ),
      findsNothing,
    );
  });

  testWidgets('a cooldown shows the wait', (tester) async {
    final loc = await pump(
      tester,
      AppUnlockState(
        keyboardNumbers: List.generate(10, (i) => i),
        showError: true,
        timeoutSeconds: 120,
      ),
    );
    expect(find.text(loc.appUnlockTryAgainIn(120)), findsOneWidget);
  });
}
