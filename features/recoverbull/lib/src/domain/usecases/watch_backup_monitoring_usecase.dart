import 'package:primitives/primitives.dart';

import '../entities/backup_monitoring.dart';
import '../recoverbull_failure.dart';
import '../recoverbull_view_scope.dart';
import '../repositories/attempt_monitoring_repository.dart';

/// Coverage and alerts of the backups the active view holds. Monitoring itself
/// keeps observing every vault of the installation.
final class WatchBackupMonitoringUsecase {
  final AttemptMonitoringRepository _repository;
  final RecoverBullViewScope _view;
  const WatchBackupMonitoringUsecase(this._repository, this._view);

  Stream<Result<BackupMonitoring, RecoverBullFailure>> execute() =>
      _repository.watchStatus().asyncMap(
        (reading) async => switch (reading) {
          Err(:final failure) => Err(failure),
          Ok(:final value) => await _view.visibleMonitoring(value),
        },
      );
}
