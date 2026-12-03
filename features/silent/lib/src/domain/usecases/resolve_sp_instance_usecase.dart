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
/// An instance stored before owners were recorded is adopted only while the
/// legacy view is the installation's sole view, from its default Bitcoin seed
/// of the instance's network: until then the shipped code opened it from that
/// seed on every load. Once another view exists its owner is unprovable and it
/// stays hidden. Hidden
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

  /// The current view generation: a mutation captures it when called and
  /// refuses if it changed before it writes.
  int get viewGeneration => _configs.setUpGeneration;

  @useResult
  Future<Result<SpInstance, SilentFailure>> execute() => _resolve(adopt: true);

  Future<Result<SpInstance, SilentFailure>> _resolve({
    required bool adopt,
  }) async {
    switch (await _configs.fetchStored()) {
      case Ok(value: null):
        return const Ok(SpInstanceAbsent());
      case Ok(
        value: (:final config, owner: final Fingerprint owner, :final revoked),
      ):
        return switch (await _view.holdsSeed(owner)) {
          Ok(value: true) => Ok(
            SpInstanceOwned(config: config, owner: owner, revoked: revoked),
          ),
          Ok() => const Ok(SpInstanceHidden()),
          Err() => _failed,
        };
      case Ok(value: (:final config, owner: null, revoked: _)):
        if (!adopt) return const Ok(SpInstanceHidden());
        return _adopt(config.network);
      case Err(failure: SilentConfigInvalid()):
        // An unreadable record has no provable owner: it stays hidden and
        // untouched in every view, the legacy one included.
        return const Ok(SpInstanceHidden());
      case Err(:final failure):
        return Err(failure);
    }
  }

  Future<Result<SpInstance, SilentFailure>> _adopt(
    BitcoinNetwork network,
  ) async {
    // Provable only while the legacy view is the installation's sole view:
    // the shipped code opened the instance from that view's default seed on
    // every load. Once a second view exists, it stays hidden for good.
    final generation = _configs.setUpGeneration;
    switch (await _isSoleLegacyView()) {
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
    // The seed above was read across several awaits. Claim only if no view
    // was switched to or created meanwhile, checked again inside the claim.
    // An unreadable scope there is a failure, never a hidden instance.
    var unreadable = false;
    final claimed = await _configs.claim(
      owner,
      stillProvable: () async {
        if (_configs.setUpGeneration != generation) return false;
        switch (await _isSoleLegacyView()) {
          case Ok(:final value):
            return value;
          case Err():
            unreadable = true;
            return false;
        }
      },
    );
    if (claimed case Err(:final failure)) return Err(failure);
    if (unreadable) return _failed;
    // Whatever the claim found, the stored record now decides.
    return _resolve(adopt: false);
  }

  Future<Result<bool, SilentFailure>> _isSoleLegacyView() async {
    for (final check in [_view.isLegacyView, _view.isSoleView]) {
      switch (await check()) {
        case Ok(value: true):
          break;
        case Ok():
          return const Ok(false);
        case Err(:final failure):
          return Err(failure);
      }
    }
    return const Ok(true);
  }
}
