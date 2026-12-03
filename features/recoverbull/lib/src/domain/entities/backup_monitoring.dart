import 'package:primitives/primitives.dart';

import 'backup_settings.dart';

enum BackupAlertKind { unexplainedActivity, lockout }

/// The presentation contract deliberately carries no backup identifier or count.
final class BackupAlert {
  final int acknowledgement;
  final BackupAlertKind kind;

  const BackupAlert(this.acknowledgement, this.kind);
}

final class BackupMonitoring {
  final bool unknown;
  final List<BackupAlert> alerts;

  BackupMonitoring({required this.unknown, required List<BackupAlert> alerts})
    : alerts = List.unmodifiable(alerts);
}

/// Internal reading that names the seeds recorded for each monitored vault: a
/// vault created, tested or restored here names its seed, while one only
/// discovered on Drive names none. Never exported to presentation consumers.
final class AttributedBackupMonitoring {
  /// Coverage is unknown whatever the vaults say (monitoring off, no consent).
  final bool coverageUnknown;
  final List<({Set<Fingerprint> owners, bool unknown})> vaults;
  final List<({Set<Fingerprint> owners, BackupAlert alert})> alerts;

  AttributedBackupMonitoring({
    required this.coverageUnknown,
    required List<({Set<Fingerprint> owners, bool unknown})> vaults,
    required List<({Set<Fingerprint> owners, BackupAlert alert})> alerts,
  }) : vaults = List.unmodifiable(vaults),
       alerts = List.unmodifiable(alerts);

  /// Every seed named by a vault or an alert.
  Set<Fingerprint> get owners => {
    for (final vault in vaults) ...vault.owners,
    for (final alert in alerts) ...alert.owners,
  };

  /// What a view holding every backup of the installation shows.
  BackupMonitoring get wholeInstallation => _project((owners) => true);

  /// What a view holding only the seeds in [held] shows: vaults and alerts that
  /// name none of them, discovered ones included, are left out.
  BackupMonitoring heldBy(Set<Fingerprint> held) =>
      _project((owners) => owners.any(held.contains));

  BackupMonitoring _project(bool Function(Set<Fingerprint>) visible) {
    final shown = vaults.where((vault) => visible(vault.owners));
    return BackupMonitoring(
      unknown:
          coverageUnknown ||
          shown.isEmpty ||
          shown.any((vault) => vault.unknown),
      alerts: [
        for (final alert in alerts)
          if (visible(alert.owners)) alert.alert,
      ],
    );
  }
}

/// Internal fencing token, never exported to presentation consumers.
final class MonitoringCheck {
  final BackupSettings settings;
  final int revision;
  final Set<String> digests;

  MonitoringCheck(this.settings, this.revision, Set<String> digests)
    : digests = Set.unmodifiable(digests);
}

final class OwnBackupOperation {
  final int id;
  final BackupSettings settings;

  const OwnBackupOperation(this.id, this.settings);
}
