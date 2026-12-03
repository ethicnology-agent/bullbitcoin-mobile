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
  Future<Result<void, SilentFailure>> execute() => _guard.exclusive(() async {
    _repository.beginTeardown();
    try {
      // Cleared first, so the route gate stops admitting SP screens even when
      // the close below fails.
      _configRepository.setIsSetUpNow(isSetUp: false);
      final closed = await _repository.dispose();
      _repository.notifySetupChanged();
      return closed;
    } finally {
      _repository.endTeardown();
    }
  });
}
