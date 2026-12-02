import 'package:access/setup.dart';
import 'package:access/src/domain/entities/unlock_attempt.dart';
import 'package:access/src/domain/usecases/attempt_unlock_with_pin_code_usecase.dart';
import 'package:access/src/domain/usecases/check_pin_backup_usecase.dart';
import 'package:access/src/domain/usecases/check_pin_code_exists_usecase.dart';
import 'package:access/src/domain/usecases/delete_pin_code_usecase.dart';
import 'package:access/src/domain/usecases/get_latest_unlock_attempt_usecase.dart';
import 'package:access/src/domain/usecases/is_pin_code_set_usecase.dart';
import 'package:access/src/domain/usecases/set_pin_code_usecase.dart';
import 'package:access/src/presentation/bloc/app_unlock_bloc.dart';
import 'package:access/src/presentation/bloc/pin_code_setting_bloc.dart';
import 'package:access/src/ui/pin_code_unlock_screen.dart';
import 'package:access/src/ui/pin_entry.dart';
import 'package:access/src/ui/screens/choose_pin_code_screen.dart';
import 'package:access/src/ui/screens/confirm_pin_code_screen.dart';
import 'package:bull_ui/bull_ui.dart'
    show BullButton, BullPinDots, BullPinPad, bullUiLocalizationsDelegate;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:primitives/primitives.dart';

import '../test_theme.dart';

class _Exists extends Mock implements CheckPinCodeExistsUsecase {}

class _Latest extends Mock implements GetLatestUnlockAttemptUsecase {}

class _Attempt extends Mock implements AttemptUnlockWithPinCodeUsecase {}

class _Set extends Mock implements SetPinCodeUsecase {}

class _Delete extends Mock implements DeletePinCodeUsecase {}

class _IsSet extends Mock implements IsPinCodeSetUsecase {}

class _Backup extends Mock implements CheckPinBackupUsecase {}

/// The PIN being typed stays in the screen: no bloc state ever holds it, the
/// eye shows and hides it, and it reaches the bloc only when submitted.
void main() {
  const pin = '135790';

  Widget app(Widget child) => MaterialApp(
    theme: accessTestTheme(Brightness.light),
    localizationsDelegates: const [
      bullUiLocalizationsDelegate,
      AccessLocalizations.delegate,
      ...GlobalMaterialLocalizations.delegates,
    ],
    supportedLocales: AccessLocalizations.supportedLocales,
    home: child,
  );

  Future<void> type(WidgetTester tester, String digits) async {
    for (final digit in digits.split('')) {
      tester
          .widget<BullPinPad>(find.byType(BullPinPad))
          .onDigit(int.parse(digit));
      await tester.pump();
    }
  }

  Finder shownDigit(String digit) =>
      find.descendant(of: find.byType(BullPinDots), matching: find.text(digit));

  Future<void> toggleEye(WidgetTester tester) async {
    tester.widget<BullPinDots>(find.byType(BullPinDots)).onToggleObscure();
    await tester.pump();
  }

  testWidgets('unlocking: no state holds the PIN, the eye shows it, and a '
      'submit hands it over once', (tester) async {
    final exists = _Exists();
    final latest = _Latest();
    final attempt = _Attempt();
    when(() => exists.execute()).thenAnswer((_) async => const Ok(true));
    when(() => latest.execute()).thenAnswer(
      (_) async =>
          Ok(UnlockAttempt(success: false, failedAttempts: 0, timeout: 0)),
    );
    when(() => attempt.execute(pin)).thenAnswer(
      (_) async =>
          Ok(UnlockAttempt(success: false, failedAttempts: 1, timeout: 0)),
    );
    final bloc = AppUnlockBloc(
      checkPinCodeExistsUsecase: exists,
      getLatestUnlockAttemptUsecase: latest,
      attemptUnlockWithPinCodeUsecase: attempt,
    );
    addTearDown(bloc.close);
    final seen = <String>[bloc.state.toString()];
    final subscription = bloc.stream.listen((s) => seen.add(s.toString()));
    addTearDown(subscription.cancel);

    await tester.pumpWidget(
      app(
        BlocProvider<AppUnlockBloc>.value(
          value: bloc,
          child: const PinCodeUnlockInputScreen(),
        ),
      ),
    );
    bloc.add(const AppUnlockStarted());
    await tester.pumpAndSettle();
    await type(tester, pin);

    expect(shownDigit('1'), findsNothing, reason: 'hidden by default');
    await toggleEye(tester);
    for (final digit in pin.split('')) {
      expect(shownDigit(digit), findsOneWidget);
    }
    await toggleEye(tester);
    expect(shownDigit('1'), findsNothing);

    tester.widget<BullButton>(find.byType(BullButton)).onPressed();
    await tester.pumpAndSettle();
    verify(() => attempt.execute(pin)).called(1);
    expect(bloc.state.showError, isTrue);
    expect(
      tester.widget<BullPinDots>(find.byType(BullPinDots)).value,
      isEmpty,
      reason: 'the screen forgot the PIN it handed over',
    );
    expect(seen.where((text) => text.contains(pin)), isEmpty);
  });

  group('setting a PIN', () {
    late _Set save;
    late PinCodeSettingBloc bloc;
    late List<String> seen;

    // Built inside each test body, so the bloc runs in the test's zone.
    void build() {
      save = _Set();
      final isSet = _IsSet();
      when(() => isSet.execute()).thenAnswer((_) async => const Ok(true));
      when(() => save.execute(any())).thenAnswer((_) async => const Ok(null));
      bloc = PinCodeSettingBloc(
        setPinCodeUsecase: save,
        deletePinCodeUsecase: _Delete(),
        isPinCodeSetUsecase: isSet,
        checkBackupUsecase: _Backup(),
        lockChanges: const Stream.empty(),
      );
      addTearDown(bloc.close);
      seen = [bloc.state.toString()];
      final subscription = bloc.stream.listen((s) => seen.add(s.toString()));
      addTearDown(subscription.cancel);
    }

    testWidgets('the eye shows and hides the new PIN', (tester) async {
      build();
      final chosen = PinEntry(maxLength: 8);
      await tester.pumpWidget(
        app(
          BlocProvider<PinCodeSettingBloc>.value(
            value: bloc,
            child: ChoosePinCodeScreen(entry: chosen),
          ),
        ),
      );
      await type(tester, pin);
      expect(chosen.length, pin.length);
      expect(shownDigit('7'), findsNothing);
      await toggleEye(tester);
      expect(shownDigit('7'), findsOneWidget);
      await toggleEye(tester);
      expect(shownDigit('7'), findsNothing);
      expect(seen.where((text) => text.contains(pin)), isEmpty);
    });

    testWidgets('a mismatch asks again, a match saves the PIN, and no state '
        'holds either', (tester) async {
      build();
      final chosen = PinEntry(maxLength: 8);
      for (final digit in pin.split('')) {
        chosen.add(int.parse(digit));
      }
      final confirmation = PinEntry(maxLength: 8);
      await tester.pumpWidget(
        app(
          BlocProvider<PinCodeSettingBloc>.value(
            value: bloc,
            child: ConfirmPinCodeScreen(
              chosen: chosen,
              confirmation: confirmation,
            ),
          ),
        ),
      );
      final loc = AccessLocalizations.of(
        tester.element(find.byType(ConfirmPinCodeScreen)),
      );
      await type(tester, '135791');
      tester.widget<BullButton>(find.byType(BullButton)).onPressed();
      await tester.pumpAndSettle();
      expect(find.text(loc.pinCodeMismatchError), findsOneWidget);
      verifyNever(() => save.execute(any()));
      expect(confirmation.length, 0);

      await type(tester, pin);
      expect(find.text(loc.pinCodeMismatchError), findsNothing);
      tester.widget<BullButton>(find.byType(BullButton)).onPressed();
      await tester.pumpAndSettle();
      verify(() => save.execute(pin)).called(1);
      expect(bloc.state.status, PinCodeSettingStatus.success);
      expect(
        seen.where((text) => text.contains(pin) || text.contains('135791')),
        isEmpty,
      );
    });
  });
}
