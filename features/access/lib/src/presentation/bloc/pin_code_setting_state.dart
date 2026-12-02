part of 'pin_code_setting_bloc.dart';

enum PinCodeSettingStatus {
  backupRequired,
  initializing,
  unlock,
  settings,
  choose,
  confirm,
  success,
  failure,
  deleted,
}

/// What the PIN setting screens show. The PIN and its confirmation being
/// typed are not part of it: the screens keep them and hand them over only in
/// [PinCodeSettingPinCodeConfirmed].
@freezed
sealed class PinCodeSettingState with _$PinCodeSettingState {
  const factory PinCodeSettingState({
    @Default(PinCodeSettingStatus.initializing) PinCodeSettingStatus status,
    @Default(PinLength.newMinimum) int minPinCodeLength,
    @Default(PinLength.maximum) int maxPinCodeLength,
    required List<int> choosePinKeyboardNumbers,
    required List<int> confirmPinKeyboardNumbers,
    @Default(false) bool isConfirming,
    @Default(false) bool isPinCodeSet,
    @Default(false) bool showConfirmationError,
    AccessFailure? failure,
  }) = _PinCodeSettingState;
  const PinCodeSettingState._();

  /// Whether a new PIN of [length] digits may be chosen.
  bool isValidPinLength(int length) =>
      length >= minPinCodeLength && length <= maxPinCodeLength;

  /// Whether a confirmation of [length] digits may be submitted now.
  bool canConfirm(int length) => length >= minPinCodeLength && !isConfirming;
}
