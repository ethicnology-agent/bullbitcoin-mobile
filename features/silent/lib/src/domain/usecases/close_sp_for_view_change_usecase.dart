import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/repositories/sp_account_repository.dart';
import 'package:silent/src/domain/repositories/sp_backend_config_repository.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/sp_session_guard.dart';

/// Closes the live account when the active wallet view changes, so nothing the
/// previous view opened stays readable from the next one.
///
/// Nothing on disk changes. The next read resolves the instance again for the
/// new view and reopens it only from a view holding the owner seed.
class CloseSpForViewChangeUsecase {
  final SpAccountRepository _repository;
  final SpBackendConfigRepository _configRepository;
  final SpSessionGuard _guard;

  CloseSpForViewChangeUsecase({
    required this._repository,
    required this._configRepository,
    required this._guard,
  });

  @useResult
  Future<Result<void, SilentFailure>> execute() {
    // Before waiting for the guard: the route gate stops admitting SP screens
    // at once, and reads still running for the previous view are discarded.
    _configRepository.invalidateSetUpNow();
    return _guard.exclusive(_close);
  }

  Future<Result<void, SilentFailure>> _close() async {
    _repository.beginTeardown();
    try {
      final closed = await _repository.dispose();
      _repository.notifySetupChanged();
      return closed;
    } finally {
      _repository.endTeardown();
    }
  }
}
