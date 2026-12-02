part of 'app_unlock_bloc.dart';

sealed class AppUnlockEvent {
  const AppUnlockEvent();
}

class AppUnlockStarted extends AppUnlockEvent {
  const AppUnlockStarted();
}

/// The user changed the PIN being typed, which the screen keeps to itself.
class AppUnlockEntryEdited extends AppUnlockEvent {
  const AppUnlockEntryEdited();
}

/// Verifies [pin], the one moment the PIN reaches the bloc. It is not kept.
class AppUnlockSubmitted extends AppUnlockEvent {
  final String pin;

  const AppUnlockSubmitted(this.pin);

  @override
  String toString() => 'AppUnlockSubmitted(<redacted>)';
}

class AppUnlockCountdownTick extends AppUnlockEvent {
  const AppUnlockCountdownTick();
}
