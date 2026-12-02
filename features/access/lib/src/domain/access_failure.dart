import 'package:primitives/primitives.dart' show Failure;

sealed class AccessFailure extends Failure {
  const AccessFailure([super.logMessage]);
}

final class AccessPinCheckFailure extends AccessFailure {
  const AccessPinCheckFailure([super.logMessage]);
}

final class AccessUnlockKeychainLockedFailure extends AccessFailure {
  const AccessUnlockKeychainLockedFailure();
}

final class AccessPinVerifyFailure extends AccessFailure {
  const AccessPinVerifyFailure([super.logMessage]);
}

/// Catch-all for unexpected storage errors. [logMessage] is for logs ONLY
/// and MUST never reach the UI.
final class AccessUnlockUnexpectedFailure extends AccessFailure {
  const AccessUnlockUnexpectedFailure([super.logMessage]);
}

/// Protecting the view needs a tested backup of [count] more seeds. The PIN was
/// not saved.
final class AccessBackupRequiredFailure extends AccessFailure {
  final int count;

  const AccessBackupRequiredFailure(this.count);
}

/// The backup state could not be read, so the view cannot be judged: neither
/// "backed up" nor "missing".
final class AccessBackupUnavailableFailure extends AccessFailure {
  const AccessBackupUnavailableFailure();
}

final class AccessPinSaveFailure extends AccessFailure {
  const AccessPinSaveFailure();
}

final class AccessPinNotSetFailure extends AccessFailure {
  const AccessPinNotSetFailure();
}

final class AccessPinSettingsKeychainLockedFailure extends AccessFailure {
  const AccessPinSettingsKeychainLockedFailure();
}

/// Catch-all. [logMessage] is for logs ONLY and MUST never reach the UI —
/// the presentation extension returns the shared generic string.
final class AccessPinSettingsUnexpectedFailure extends AccessFailure {
  const AccessPinSettingsUnexpectedFailure([super.logMessage]);
}

/// A new PIN needs at least six digits. The PIN in force was kept.
final class AccessPinTooShortFailure extends AccessFailure {
  const AccessPinTooShortFailure();
}

/// Too many failed attempts: a new PIN can be proposed in [seconds].
final class AccessPinCooldownFailure extends AccessFailure {
  final int seconds;

  const AccessPinCooldownFailure(this.seconds);
}

/// The new PIN must be one already in use: the installation holds as many
/// PINs as it can. The PIN in force was kept.
final class AccessPinLimitFailure extends AccessFailure {
  const AccessPinLimitFailure();
}
