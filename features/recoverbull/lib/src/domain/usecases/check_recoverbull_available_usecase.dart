import 'package:secrets/storage.dart' show InstallationWideStores;

/// Whether RecoverBull may run (R3). Its journal, server session, backup
/// records and drive vaults serve the whole installation, so every operation
/// is refused while the installation-wide stores are off.
final class CheckRecoverBullAvailableUsecase {
  final InstallationWideStores _installation;

  const CheckRecoverBullAvailableUsecase(this._installation);

  Future<bool> execute() async => !await _installation.off();
}
