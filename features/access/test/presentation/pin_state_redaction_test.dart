import 'package:access/src/domain/usecases/check_pin_backup_usecase.dart';
import 'package:access/src/domain/usecases/delete_pin_code_usecase.dart';
import 'package:access/src/domain/usecases/is_pin_code_set_usecase.dart';
import 'package:access/src/domain/usecases/set_pin_code_usecase.dart';
import 'package:access/src/presentation/bloc/app_unlock_bloc.dart';
import 'package:access/src/presentation/bloc/pin_code_setting_bloc.dart';
import 'package:flutter/foundation.dart' show DiagnosticableTree;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:primitives/primitives.dart';

class _Set extends Mock implements SetPinCodeUsecase {}

class _Delete extends Mock implements DeletePinCodeUsecase {}

class _IsSet extends Mock implements IsPinCodeSetUsecase {}

class _Backup extends Mock implements CheckPinBackupUsecase {}

/// A PIN typed on a PIN screen never appears in a state's text: bloc
/// observers, logs and the inspector print states.
void main() {
  const pin = '135790';

  void expectRedacted(Object state) {
    expect(state.toString(), isNot(contains(pin)));
    if (state is DiagnosticableTree) {
      expect(state.toStringDeep(), isNot(contains(pin)));
    }
  }

  test('the setting state prints no PIN', () {
    expectRedacted(
      const PinCodeSettingState(
        choosePinKeyboardNumbers: [],
        confirmPinKeyboardNumbers: [],
        pinCode: pin,
        pinCodeConfirmation: pin,
      ),
    );
  });

  test('the unlock state prints no PIN', () {
    expectRedacted(const AppUnlockState(keyboardNumbers: [], pinCode: pin));
  });

  test('the setting flow forgets the PIN once it is saved', () async {
    final save = _Set();
    final isSet = _IsSet();
    when(() => save.execute(pin)).thenAnswer((_) async => const Ok(null));
    when(() => isSet.execute()).thenAnswer((_) async => const Ok(true));
    final bloc = PinCodeSettingBloc(
      setPinCodeUsecase: save,
      deletePinCodeUsecase: _Delete(),
      isPinCodeSetUsecase: isSet,
      checkBackupUsecase: _Backup(),
      lockChanges: const Stream.empty(),
    );
    addTearDown(bloc.close);
    for (final digit in pin.split('')) {
      bloc
        ..add(PinCodeSettingPinCodeNumberAdded(int.parse(digit)))
        ..add(PinCodeSettingPinCodeConfirmationNumberAdded(int.parse(digit)));
    }
    bloc.add(const PinCodeSettingPinCodeConfirmed());
    final saved = await bloc.stream.firstWhere(
      (s) => s.status == PinCodeSettingStatus.success,
    );
    verify(() => save.execute(pin)).called(1);
    expect(saved.pinCode, isEmpty);
    expect(saved.pinCodeConfirmation, isEmpty);
  });
}
