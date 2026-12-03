import 'dart:async';

import 'package:primitives/primitives.dart';

import '../entities/backup_monitoring.dart';
import '../recoverbull_failure.dart';
import '../recoverbull_view_scope.dart';
import '../repositories/attempt_monitoring_repository.dart';

/// Coverage and alerts of the backups the open view holds. Monitoring itself
/// keeps observing every vault of the installation.
final class WatchBackupMonitoringUsecase {
  final AttemptMonitoringRepository _repository;
  final RecoverBullViewScope _views;
  const WatchBackupMonitoringUsecase(this._repository, this._views);

  /// Re-projects the latest reading on every journal change and on every lock
  /// or view switch, so the previous view's alerts never outlive it.
  Stream<Result<BackupMonitoring, RecoverBullFailure>> execute() {
    final events =
        StreamController<Result<BackupMonitoring, RecoverBullFailure>>();
    StreamSubscription<Result<AttributedBackupMonitoring, RecoverBullFailure>>?
    readings;
    StreamSubscription<void>? switches;
    Result<AttributedBackupMonitoring, RecoverBullFailure>? latest;
    var projecting = Future<void>.value();

    void project() {
      final reading = latest;
      if (reading == null) return;
      projecting = projecting.then((_) async {
        final shown = switch (reading) {
          Err(:final failure) => Err<BackupMonitoring, RecoverBullFailure>(
            failure,
          ),
          Ok(:final value) => await _views.visibleMonitoring(value),
        };
        // A view closed during the projection: the switch already queued
        // the projection for the view now open.
        if (shown case Err(failure: VaultContextChangedFailure())) return;
        if (!events.isClosed) events.add(shown);
      });
    }

    Future<void> stop() async {
      await readings?.cancel();
      await switches?.cancel();
      readings = null;
      switches = null;
    }

    events.onListen = () {
      readings = _repository.watchStatus().listen(
        (reading) {
          latest = reading;
          project();
        },
        onError: events.addError,
        onDone: () async {
          await stop();
          await projecting;
          await events.close();
        },
      );
      switches = _views.changes.listen((_) => project());
    };
    events.onCancel = stop;
    return events.stream;
  }
}
