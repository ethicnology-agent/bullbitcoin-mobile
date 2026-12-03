import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

import 'entities/backup_monitoring.dart';
import 'recoverbull_failure.dart';

/// What the active view holds, as far as backups need it.
///
/// `Ok(false)` hides the subject as if it did not exist; an unreadable view is
/// an `Err` and becomes a visible generic failure, never an empty answer.
abstract interface class RecoverBullViewScope {
  /// Whether the active view holds the seed [fingerprint].
  @useResult
  Future<Result<bool, RecoverBullFailure>> holdsSeed(Fingerprint fingerprint);

  /// Whether every backup of the installation belongs to the active view, so a
  /// backup whose seed cannot be established before it is shown (a Google
  /// Drive listing, a vault only discovered on Drive) may be shown or deleted.
  ///
  /// When false, callers present the refusal as an ordinary unavailable state.
  @useResult
  Future<Result<bool, RecoverBullFailure>> holdsWholeInstallation();
}

extension UnattributedBackups on RecoverBullViewScope {
  /// The failure refusing an operation that could expose or remove a backup of
  /// another view, or null when the active view holds every backup.
  ///
  /// The refusal is the ordinary unavailable failure, so it reads like any
  /// other Drive outage.
  Future<RecoverBullFailure?> refuseUnattributed() async =>
      switch (await holdsWholeInstallation()) {
        Ok(value: true) => null,
        Ok(value: false) => const RecoverBullUnexpectedFailure(),
        Err(:final failure) => failure,
      };
}

extension VisibleMonitoring on RecoverBullViewScope {
  /// The coverage and alerts of the vaults whose seeds this view holds; a
  /// vault naming no seed shows only when the view holds every backup.
  Future<Result<BackupMonitoring, RecoverBullFailure>> visibleMonitoring(
    AttributedBackupMonitoring reading,
  ) async {
    switch (await holdsWholeInstallation()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: true):
        return Ok(reading.wholeInstallation);
      case Ok(value: false):
    }
    final held = <Fingerprint>{};
    for (final owner in reading.owners) {
      switch (await holdsSeed(owner)) {
        case Err(:final failure):
          return Err(failure);
        case Ok(value: true):
          held.add(owner);
        case Ok(value: false):
      }
    }
    return Ok(reading.heldBy(held));
  }
}
