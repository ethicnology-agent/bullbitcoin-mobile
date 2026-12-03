import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/entities/sp_instance.dart';
import 'package:silent/src/domain/ports/sp_account_files_port.dart';
import 'package:silent/src/domain/repositories/sp_backend_config_repository.dart';
import 'package:silent/src/domain/usecases/resolve_sp_instance_usecase.dart';
import 'package:silent/src/domain/silent_failure.dart';

class CheckSpWalletSetupUsecase {
  final SpBackendConfigRepository _configRepository;
  final ResolveSpInstanceUsecase _instances;
  final SpAccountFilesPort _files;

  CheckSpWalletSetupUsecase({
    required this._configRepository,
    required this._instances,
    required this._files,
  });

  /// The SP wallet is set up when a backend config the active view owns is
  /// stored and no `.revoked` sentinel is present. Only those two "not configured" signals read as
  /// false; a failed config or sentinel read is `Err`, never a silent
  /// "not set up".
  /// Keep in sync with `EnsureSpSessionUsecase`.
  ///
  /// A view change during the reads makes the answer stale: it is reported as
  /// not set up and never written to the route cache, so a read authorized for
  /// the previous view cannot admit the next one.
  Future<Result<bool, SilentFailure>> execute() async {
    final generation = _configRepository.setUpGeneration;
    final result = await _read();
    if (_configRepository.setUpGeneration != generation) return const Ok(false);
    if (result case Ok(:final value)) {
      _configRepository.setIsSetUpNow(isSetUp: value);
    }
    return result;
  }

  Future<Result<bool, SilentFailure>> _read() async {
    switch (await _instances.execute()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: SpInstanceOwned(revoked: false)):
        break;
      case Ok():
        return const Ok(false);
    }

    return switch (await _files.hasRevokedSentinel()) {
      Ok(value: true) => const Ok(false),
      Ok() => const Ok(true),
      Err(:final failure) => Err(failure),
    };
  }
}
