import 'package:flutter/widgets.dart';

import '../../generated/l10n/views_localizations.dart';
import '../domain/views_failure.dart';

/// The message a failure shows. The unexpected case is generic on purpose,
/// every refused PIN reads the same, and no message counts attempts.
extension ViewsFailureL10n on ViewsFailure {
  String toTranslated(BuildContext context) {
    final l10n = ViewsLocalizations.of(context);
    return switch (this) {
      ViewsUnavailableFailure() => l10n.viewsUnavailable,
      ViewsLastViewFailure() => l10n.viewLastCannotDelete,
      ViewsHoldsSecretsFailure() => l10n.viewSeedBackupRequired,
      ViewsInUseFailure() => l10n.viewInUseCannotDelete,
      ViewsInvalidNameFailure() => l10n.viewNameInvalid,
      ViewsPinRefusedFailure() => l10n.viewsPinRefused,
      ViewsPinCooldownFailure(:final remaining) => _cooldown(l10n, remaining),
      ViewsBackupRequiredFailure() => l10n.viewsBackupRequired,
      ViewsUnsupportedFailure() => l10n.viewsUnsupported,
      ViewsUnexpectedFailure() => l10n.viewsSomethingWentWrong,
    };
  }
}

/// The wait, rounded up: whole minutes from one minute on, else seconds.
String _cooldown(ViewsLocalizations l10n, Duration remaining) {
  final seconds = (remaining.inMilliseconds / 1000).ceil();
  if (seconds < 60) {
    return l10n.viewsPinCooldownSeconds(seconds < 1 ? 1 : seconds);
  }
  return l10n.viewsPinCooldownMinutes((seconds / 60).ceil());
}
