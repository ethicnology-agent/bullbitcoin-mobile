import 'dart:async';
import 'dart:convert';

import 'package:bull_logger/bull_logger.dart';

import 'package:secrets/secrets.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/data/mappers/sp_backend_config_mapper.dart';
import 'package:silent/src/data/sp_backend_config_model.dart';
import 'package:silent/src/domain/repositories/sp_backend_config_repository.dart';
import 'package:silent/src/domain/entities/sp_backend_config.dart';
import 'package:silent/src/domain/silent_failure.dart';

class KeyValueSpBackendConfigRepository implements SpBackendConfigRepository {
  final SilentPaymentKeychain _storage;

  // Cached view of "is set up" for the GoRouter redirect, which cannot await.
  bool _isSetUp = false;

  // Writes are read-modify-write on one keychain entry, so they run one at a
  // time: a claim must never write back a record a delete just removed.
  Future<void> _writes = Future.value();

  KeyValueSpBackendConfigRepository({required this._storage});

  @override
  bool get isSetUpNow => _isSetUp;

  @override
  void setIsSetUpNow({required bool isSetUp}) => _isSetUp = isSetUp;

  int _setUpGeneration = 0;

  @override
  int get setUpGeneration => _setUpGeneration;

  @override
  void invalidateSetUpNow() {
    _setUpGeneration++;
    _isSetUp = false;
  }

  @override
  Future<Result<void, SilentFailure>> save(SpBackendConfig config) =>
      _serialized(() async {
        switch (await fetchStored()) {
          case Ok(:final value):
            return _write(
              config,
              owner: value?.owner,
              revoked: value?.revoked ?? false,
            );
          case Err(failure: SilentConfigInvalid()):
            return _write(config);
          case Err(:final failure):
            return Err(failure);
        }
      });

  @override
  Future<Result<void, SilentFailure>> saveOwned(
    SpBackendConfig config,
    Fingerprint owner,
  ) => _serialized(() => _write(config, owner: owner));

  @override
  Future<Result<bool, SilentFailure>> claim(
    Fingerprint owner, {
    required Future<bool> Function() stillProvable,
  }) => _serialized(() async {
    switch (await fetchStored()) {
      case Ok(value: (:final config, owner: null, revoked: false)):
        if (!await stillProvable()) return const Ok(false);
        return switch (await _write(config, owner: owner)) {
          Ok() => const Ok(true),
          Err(:final failure) => Err(failure),
        };
      case Ok():
      case Err(failure: SilentConfigInvalid()):
        return const Ok(false);
      case Err(:final failure):
        return Err(failure);
    }
  });

  @override
  Future<Result<bool, SilentFailure>> markRevoked() => _serialized(() async {
    switch (await fetchStored()) {
      case Ok(value: (:final config, :final owner, revoked: _)):
        return switch (await _write(config, owner: owner, revoked: true)) {
          Ok() => const Ok(true),
          Err(:final failure) => Err(failure),
        };
      case Ok():
        return const Ok(false);
      case Err(:final failure):
        return Err(failure);
    }
  });

  Future<T> _serialized<T>(Future<T> Function() body) {
    final result = _writes.then((_) => body());
    _writes = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<Result<void, SilentFailure>> _write(
    SpBackendConfig config, {
    Fingerprint? owner,
    bool revoked = false,
  }) async {
    try {
      final result = await _storage.writeBackend(
        jsonEncode(
          SpBackendConfigMapper.toModel(
            config,
            owner: owner,
            revoked: revoked,
          ).toJson(),
        ),
      );
      if (result case Err(:final failure)) {
        return Err(
          SilentUnexpected(
            'SP backend config save failed: ${failure.logMessage}',
          ),
        );
      }
      return const Ok(null);
    } catch (e) {
      return Err(SilentUnexpected('SP backend config save failed: $e'));
    }
  }

  @override
  Future<Result<SpBackendConfig?, SilentFailure>> fetch() async =>
      switch (await fetchStored()) {
        Ok(:final value) => Ok(value?.config),
        Err(:final failure) => Err(failure),
      };

  @override
  Future<Result<SpStoredBackend?, SilentFailure>> fetchStored() async {
    final String? jsonString;
    try {
      switch (await _storage.readBackend()) {
        case Ok(:final value):
          jsonString = value;
        case Err(:final failure):
          return Err(
            SilentUnexpected(
              'SP backend config read failed: ${failure.logMessage}',
            ),
          );
      }
    } catch (e) {
      // A locked keystore must not throw past the repository boundary.
      return Err(SilentUnexpected('SP backend config read failed: $e'));
    }
    if (jsonString == null || jsonString.isEmpty) {
      return const Ok(null);
    }
    // Corrupt JSON (FormatException) or an unknown network name (ArgumentError
    // from SpNetwork.values.byName) become a typed failure, kept apart from a
    // read failure so a locked keystore is not reported as a bad config.
    try {
      final json = jsonDecode(jsonString) as Map<String, dynamic>;
      return Ok(
        SpBackendConfigMapper.toStored(SpBackendConfigModel.fromJson(json)),
      );
    } catch (e) {
      // Logged here because the callers that fold this to "no config" cannot.
      log.warning('SP backend config parse failed: $e');
      return Err(SilentConfigInvalid('SP backend config parse failed: $e'));
    }
  }

  @override
  Future<Result<void, SilentFailure>> delete() => _serialized(() async {
    try {
      final result = await _storage.deleteBackend();
      if (result case Err(:final failure)) {
        return Err(
          SilentUnexpected(
            'SP backend config delete failed: ${failure.logMessage}',
          ),
        );
      }
      return const Ok(null);
    } catch (e) {
      return Err(SilentUnexpected('SP backend config delete failed: $e'));
    }
  });
}
