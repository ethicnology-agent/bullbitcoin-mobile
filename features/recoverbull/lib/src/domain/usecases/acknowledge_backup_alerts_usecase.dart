import 'package:primitives/primitives.dart';

import '../entities/backup_monitoring.dart';
import '../recoverbull_failure.dart';
import '../recoverbull_view_scope.dart';
import '../repositories/attempt_monitoring_repository.dart';

final class AcknowledgeBackupAlertsUsecase {
  final AttemptMonitoringRepository _repository;
  final RecoverBullViewScope _views;
  const AcknowledgeBackupAlertsUsecase(this._repository, this._views);
  Future<Result<void, RecoverBullFailure>> execute(
    List<BackupAlert> alerts,
  ) async {
    // Only alerts the open view shows now, and only while it stays open: a
    // list read before a view switch never acknowledges another view's alert.
    final RecoverBullView view;
    switch (await _views.current()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        view = value;
    }
    final Set<int> visible;
    switch (await _repository.status()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        switch (await view.visibleMonitoring(value)) {
          case Err(:final failure):
            return Err(failure);
          case Ok(:final value):
            visible = {for (final alert in value.alerts) alert.acknowledgement};
        }
    }
    for (final alert in alerts) {
      if (!visible.contains(alert.acknowledgement)) continue;
      if (!view.isCurrent) return const Err(VaultContextChangedFailure());
      if (await _repository.acknowledge(alert.acknowledgement) case Err(
        :final failure,
      )) {
        return Err(failure);
      }
    }
    return const Ok(null);
  }
}
