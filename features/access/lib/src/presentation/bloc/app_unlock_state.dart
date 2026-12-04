part of 'app_unlock_bloc.dart';

enum AppUnlockStatus { initial, inProgress, success, failure }

/// What the unlock screen shows. The PIN being typed is not part of it: the
/// screen keeps it and hands it over only in [AppUnlockSubmitted].
@freezed
sealed class AppUnlockState with _$AppUnlockState {
  const factory AppUnlockState({
    @Default(AppUnlockStatus.initial) AppUnlockStatus status,
    @Default(PinLength.unlockMinimum) int minPinCodeLength,
    @Default(PinLength.maximum) int maxPinCodeLength,
    required List<int> keyboardNumbers,
    @Default(false) bool isVerifying,
    @Default(0) int timeoutSeconds,
    @Default(false) bool showError,
    AccessFailure? failure,
  }) = _AppUnlockState;
  const AppUnlockState._();

  /// Whether digits may be typed now.
  bool get acceptsEntry =>
      status != AppUnlockStatus.success &&
      !isVerifying &&
      // An active cooldown bars entry: the usecase would refuse to verify
      // anyway, so don't even arm the pad.
      timeoutSeconds == 0;

  /// Whether a PIN of [length] digits may be submitted now.
  bool canSubmit(int length) =>
      acceptsEntry && length >= minPinCodeLength && length <= maxPinCodeLength;
}
