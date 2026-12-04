import 'package:ark/ark.dart';
import 'package:primitives/primitives.dart';

import '../ark_failure.dart';
import '../ark_provisioning_port.dart';
import '../ark_view_scope.dart';
import '../repositories/ark_repository.dart';
import '../repositories/ark_preferences_repository.dart';

final class EnableArkUsecase {
  final ArkRepository _repository;
  final ArkProvisioningPort _provisioning;
  final ArkPreferencesRepository _preferences;
  final ArkViewScope _scope;
  const EnableArkUsecase(
    this._repository,
    this._preferences,
    this._provisioning,
    this._scope,
  );

  Future<Result<ArkSnapshot, ArkFailure>> execute(
    ArkAccountConfig config, {
    required bool privacyDisclosureAccepted,
  }) async {
    if (!privacyDisclosureAccepted) {
      return const Err(ArkPrivacyDisclosureFailure());
    }
    if (!NetworkCapabilities.supports(
      config.id.network,
      NetworkCapability.ark,
    )) {
      return const Err(ArkNetworkUnavailableFailure());
    }
    // Before any custody is provisioned: a seed the view does not hold is
    // never given an Ark account from this view.
    if (await admitArkAccount(_scope, config.id) case Err(:final failure)) {
      return Err(failure);
    }
    final result = await _provisioning.run(
      config,
      () => _repository.create(config),
    );
    if (result case Ok(:final value)) {
      if (value.account != config.id) return const Err(ArkUnexpectedFailure());
      if (value.recovery != ArkRecoveryStatus.complete) {
        return const Err(ArkAccountRecoveryFailure());
      }
      final stored = await _preferences.setEnabled(config.id, true);
      if (stored case Err(:final failure)) return Err(failure);
    }
    return result;
  }
}
