import 'package:access/src/presentation/bloc/app_unlock_bloc.dart';
import 'package:access/src/presentation/bloc/pin_code_setting_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:secrets/storage.dart' show PinLength;

/// Every PIN screen takes the lengths the inventory enforces, so the longest
/// PIN one can choose is one the unlock screen can type.
void main() {
  test('the PIN screens use the lengths of the inventory', () {
    const setting = PinCodeSettingState(
      choosePinKeyboardNumbers: [],
      confirmPinKeyboardNumbers: [],
    );
    expect(setting.minPinCodeLength, PinLength.newMinimum);
    expect(setting.maxPinCodeLength, PinLength.maximum);
    const unlock = AppUnlockState(keyboardNumbers: []);
    expect(unlock.minPinCodeLength, PinLength.unlockMinimum);
    expect(unlock.maxPinCodeLength, PinLength.maximum);
  });
}
