part of 'pin_code_setting_bloc.dart';

sealed class PinCodeSettingEvent {
  const PinCodeSettingEvent();
}

class PinCodeSettingInitialized extends PinCodeSettingEvent {
  const PinCodeSettingInitialized();
}

class PinCodeSettingStarted extends PinCodeSettingEvent {
  const PinCodeSettingStarted();
}

class PinCodeSettingPinCodeChosen extends PinCodeSettingEvent {
  const PinCodeSettingPinCodeChosen();
}

/// The user changed the confirmation being typed, which the screen keeps.
class PinCodeSettingConfirmationEdited extends PinCodeSettingEvent {
  const PinCodeSettingConfirmationEdited();
}

/// Saves [pin] when [confirmation] repeats it: the one moment the PIN reaches
/// the bloc. Neither is kept.
class PinCodeSettingPinCodeConfirmed extends PinCodeSettingEvent {
  final String pin;
  final String confirmation;

  const PinCodeSettingPinCodeConfirmed({
    required this.pin,
    required this.confirmation,
  });

  @override
  String toString() => 'PinCodeSettingPinCodeConfirmed(<redacted>)';
}

class PinCodeCreate extends PinCodeSettingEvent {
  const PinCodeCreate();
}

class PinCodeDelete extends PinCodeSettingEvent {
  const PinCodeDelete();
}
