import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/entities/sp_backend_config.dart';
import 'package:silent/src/domain/entities/sp_instance.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/usecases/resolve_sp_instance_usecase.dart';
import 'package:meta/meta.dart';

/// Reads the stored SP backend config for the settings form, so the cubit
/// depends on a use case instead of the repository directly. `Ok(null)` when
/// the active view sees no instance.
class LoadSpBackendConfigUsecase {
  final ResolveSpInstanceUsecase _instances;

  LoadSpBackendConfigUsecase({required this._instances});

  @useResult
  Future<Result<SpBackendConfig?, SilentFailure>> execute() async =>
      switch (await _instances.execute()) {
        Ok(value: SpInstance(:final visibleConfig)) => Ok(visibleConfig),
        Err(:final failure) => Err(failure),
      };
}
