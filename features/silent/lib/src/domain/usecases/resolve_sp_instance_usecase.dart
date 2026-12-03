import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/entities/sp_instance.dart';
import 'package:silent/src/domain/ports/silent_view_scope.dart';
import 'package:silent/src/domain/repositories/sp_backend_config_repository.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/usecases/get_sp_secret_usecase.dart';

/// Reads the single Silent Payments instance and decides whether the active
/// view may see it: only a view holding the owner seed does.
///
/// An instance stored before owners were recorded is adopted by the legacy
/// view, which opened it from its default Bitcoin seed of the instance's
/// network; any other view cannot prove its owner and sees it hidden. Hidden
/// data is never written to: adoption only adds the owner, and only while the
/// record still has none.
class ResolveSpInstanceUsecase {
  final SpBackendConfigRepository _configs;
  final SilentViewScope _view;
  final ReadSilentFingerprint _readDefaultFingerprint;

  ResolveSpInstanceUsecase({
    required this._configs,
    required this._view,
    required this._readDefaultFingerprint,
  });

  static const _failed = Err<SpInstance, SilentFailure>(
    SilentUnexpected('SP instance ownership read failed'),
  );

  @useResult
  Future<Result<SpInstance, SilentFailure>> execute() => _resolve(adopt: true);

  Future<Result<SpInstance, SilentFailure>> _resolve({
    required bool adopt,
  }) async {
    switch (await _configs.fetchStored()) {
      case Ok(value: null):
        return const Ok(SpInstanceAbsent());
      case Ok(value: (:final config, owner: final Fingerprint owner)):
        return switch (await _view.holdsSeed(owner)) {
          Ok(value: true) => Ok(SpInstanceOwned(config: config, owner: owner)),
          Ok() => const Ok(SpInstanceHidden()),
          Err() => _failed,
        };
      case Ok(value: (:final config, owner: null)):
        if (!adopt) return const Ok(SpInstanceHidden());
        return _adopt(config.network);
      case Err(failure: SilentConfigInvalid()):
        return _unreadable();
      case Err(:final failure):
        return Err(failure);
    }
  }

  // An unreadable record has no provable owner. The legacy view keeps the
  // shipped behaviour, where setup replaces it; every other view leaves it
  // alone and hidden.
  Future<Result<SpInstance, SilentFailure>> _unreadable() async =>
      switch (await _view.isLegacyView()) {
        Ok(value: true) => const Ok(SpInstanceAbsent()),
        Ok() => const Ok(SpInstanceHidden()),
        Err() => _failed,
      };

  Future<Result<SpInstance, SilentFailure>> _adopt(
    BitcoinNetwork network,
  ) async {
    switch (await _view.isLegacyView()) {
      case Ok(value: true):
        break;
      case Ok():
        return const Ok(SpInstanceHidden());
      case Err():
        return _failed;
    }
    final Fingerprint owner;
    switch (await _readDefaultFingerprint(network)) {
      case Ok(value: final Fingerprint fingerprint):
        owner = fingerprint;
      case Ok():
        return const Ok(SpInstanceHidden());
      case Err():
        return _failed;
    }
    switch (await _view.holdsSeed(owner)) {
      case Ok(value: true):
        break;
      case Ok():
        return const Ok(SpInstanceHidden());
      case Err():
        return _failed;
    }
    if (await _configs.claim(owner) case Err(:final failure)) {
      return Err(failure);
    }
    // Whatever the claim found, the stored record now decides.
    return _resolve(adopt: false);
  }
}
