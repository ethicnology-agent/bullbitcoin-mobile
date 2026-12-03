import 'package:ark/ark.dart';
import 'package:primitives/primitives.dart';

import '../ark_account_selection_port.dart';
import '../ark_failure.dart';
import '../ark_view_scope.dart';
import '../repositories/ark_preferences_repository.dart';

final class ArkSettings {
  final ArkAccountConfig config;
  final bool enabled;
  const ArkSettings(this.config, this.enabled);
}

/// The selected account, only while the active view holds its seed. A
/// hidden selection is unavailable: it is never replaced by another account.
final class LoadArkSettingsUsecase {
  final ArkAccountSelectionPort _selection;
  final ArkPreferencesRepository _preferences;
  final ArkViewScope _scope;
  const LoadArkSettingsUsecase(this._selection, this._preferences, this._scope);
  Future<Result<ArkSettings, ArkFailure>> execute() async {
    switch (await _selection.selectedAccount()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        final ArkViewAdmission admission;
        switch (await admitArkAccount(_scope, value.id)) {
          case Err(:final failure):
            return Err(failure);
          case Ok(value: final admitted):
            admission = admitted;
        }
        final enabled = await _preferences.isEnabled(value.id);
        // A lock or a view switch during the read makes it stale.
        if (!await admission.isCurrent()) {
          return const Err(ArkServiceUnavailableFailure());
        }
        return enabled.map((enabled) => ArkSettings(value, enabled));
    }
  }
}
