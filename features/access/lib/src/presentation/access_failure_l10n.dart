import 'package:access/src/access_l10n.dart';
import 'package:access/src/domain/access_failure.dart';
import 'package:flutter/widgets.dart';

/// Keeps operation-specific messages; diagnostic strings never reach the UI.
extension AccessFailureL10n on AccessFailure {
  String toTranslated(BuildContext context) => switch (this) {
    AccessPinCheckFailure() ||
    AccessUnlockKeychainLockedFailure() => context.loc.appUnlockPinCheckError,
    AccessPinVerifyFailure() => context.loc.appUnlockPinVerifyError,
    AccessBackupRequiredFailure(:final count) =>
      context.loc.pinCodeBackupRequiredCount(count),
    AccessBackupUnavailableFailure() => context.loc.pinCodeBackupUnavailable,
    AccessPinSaveFailure() => context.loc.pinCodeSaveError,
    AccessPinNotSetFailure() => context.loc.pinCodeNotSetError,
    AccessPinTooShortFailure() => context.loc.pinCodeTooShortError,
    AccessPinRejectedFailure() => context.loc.pinCodeRejectedError,
    AccessPinCooldownFailure(:final seconds) => context.loc.appUnlockTryAgainIn(
      seconds,
    ),
    AccessPinSettingsKeychainLockedFailure() ||
    AccessUnlockUnexpectedFailure() ||
    AccessPinSettingsUnexpectedFailure() => context.loc.oopsSomethingWentWrong,
  };
}
