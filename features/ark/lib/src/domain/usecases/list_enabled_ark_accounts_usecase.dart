import 'package:ark/ark.dart';
import 'package:primitives/primitives.dart';

import '../ark_failure.dart';
import '../ark_view_scope.dart';
import '../repositories/ark_account_registry_repository.dart';
import '../repositories/ark_preferences_repository.dart';

/// Local inventory and routing preference only. Pasting an address never opens
/// bark or a source wallet, and never treats an unreadable inventory as empty.
/// Lists only accounts whose seed the active view holds; an unreadable view
/// scope is a failure, never an empty list.
final class ListEnabledArkAccountsUsecase {
  final ArkAccountRegistryRepository _registry;
  final ArkPreferencesRepository _preferences;
  final ArkViewScope _scope;
  const ListEnabledArkAccountsUsecase(
    this._registry,
    this._preferences,
    this._scope,
  );
  Future<Result<List<ArkAccountId>, ArkFailure>> execute(
    BitcoinNetwork network,
  ) async {
    if (!NetworkCapabilities.supports(network, NetworkCapability.ark)) {
      return const Err(ArkNetworkUnavailableFailure());
    }
    // The list belongs to the session in use when it started; a lock or a
    // view switch meanwhile discards it.
    final Object session;
    switch (await _scope.session()) {
      case Err():
        return const Err(ArkFeatureStorageFailure());
      case Ok(:final value):
        session = value;
    }
    switch (await _registry.list()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        final accounts = <ArkAccountId>[];
        for (final config in value.where(
          (config) => config.id.network == network,
        )) {
          switch (await _scope.holdsSeed(config.id.parent)) {
            case Err():
              return const Err(ArkFeatureStorageFailure());
            case Ok(value: false):
              continue;
            case Ok():
              break;
          }
          switch (await _preferences.isEnabled(config.id)) {
            case Err(:final failure):
              return Err(failure);
            case Ok(value: true):
              accounts.add(config.id);
            case Ok():
              break;
          }
        }
        final now = await _scope.session();
        if (now case Ok(:final value) when value == session) {
          return Ok(List.unmodifiable(accounts));
        }
        return const Err(ArkServiceUnavailableFailure());
    }
  }
}
