import 'package:primitives/primitives.dart';
import 'package:silent/src/data/sp_backend_config_model.dart';
import 'package:silent/src/domain/entities/sp_backend_config.dart';
import 'package:silent/src/domain/repositories/sp_backend_config_repository.dart';

/// Maps between the [SpBackendConfig] entity and its wire [SpBackendConfigModel].
abstract final class SpBackendConfigMapper {
  static SpBackendConfig toEntity(SpBackendConfigModel model) =>
      SpBackendConfig(
        network: model.network,
        blindbitUrl: model.blindbitUrl,
        electrumUrl: model.electrumUrl,
        fetchConcurrencyFactor: model.fetchConcurrencyFactor,
        matchConcurrencyFactor: model.matchConcurrencyFactor,
        minScanAmountSat: model.minScanAmountSat,
      );

  /// Throws [ArgumentError] on a malformed owner, like [toEntity] on a broken
  /// config: the repository reports both as an invalid record.
  static SpStoredBackend toStored(SpBackendConfigModel model) {
    final owner = model.ownerFingerprint;
    return (
      config: toEntity(model),
      owner: owner == null ? null : Fingerprint(owner),
      revoked: model.revoked,
    );
  }

  static SpBackendConfigModel toModel(
    SpBackendConfig config, {
    Fingerprint? owner,
    bool revoked = false,
  }) => SpBackendConfigModel(
    network: config.network,
    blindbitUrl: config.blindbitUrl,
    electrumUrl: config.electrumUrl,
    fetchConcurrencyFactor: config.fetchConcurrencyFactor,
    matchConcurrencyFactor: config.matchConcurrencyFactor,
    minScanAmountSat: config.minScanAmountSat,
    ownerFingerprint: owner?.hex,
    revoked: revoked,
  );
}
