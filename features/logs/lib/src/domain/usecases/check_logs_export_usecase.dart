import 'package:secrets/storage.dart' show InstallationWideStores;

/// Whether support logs may leave the device. The log files hold the activity
/// of every view, so sharing and exporting are refused while the
/// installation-wide stores are off (R3); viewing on the device stays.
final class CheckLogsExportUsecase {
  final InstallationWideStores _installation;

  const CheckLogsExportUsecase(this._installation);

  Future<bool> execute() async => !await _installation.off();
}
