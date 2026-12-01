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

class PinCodeSettingPinCodeNumberAdded extends PinCodeSettingEvent {
  final int number;

  const PinCodeSettingPinCodeNumberAdded(this.number);
}

class PinCodeSettingPinCodeNumberRemoved extends PinCodeSettingEvent {
  const PinCodeSettingPinCodeNumberRemoved();
}

class PinCodeSettingPinCodeChosen extends PinCodeSettingEvent {
  const PinCodeSettingPinCodeChosen();
}

class PinCodeSettingPinCodeConfirmationNumberAdded extends PinCodeSettingEvent {
  final int number;

  const PinCodeSettingPinCodeConfirmationNumberAdded(this.number);
}

class PinCodeSettingPinCodeConfirmationNumberRemoved
    extends PinCodeSettingEvent {
  const PinCodeSettingPinCodeConfirmationNumberRemoved();
}

class PinCodeSettingPinCodeConfirmed extends PinCodeSettingEvent {
  /// The current PIN, proven again by the change; used by the handler and
  /// never kept in state.
  final String? currentPin;

  const PinCodeSettingPinCodeConfirmed({this.currentPin});
}

class PinCodeSettingPinCodeObscureToggled extends PinCodeSettingEvent {
  const PinCodeSettingPinCodeObscureToggled();
}

class PinCodeCreate extends PinCodeSettingEvent {
  const PinCodeCreate();
}

class PinCodeDelete extends PinCodeSettingEvent {
  /// The current PIN, proven again by the removal; never kept in state.
  final String? currentPin;

  const PinCodeDelete({this.currentPin});
}
