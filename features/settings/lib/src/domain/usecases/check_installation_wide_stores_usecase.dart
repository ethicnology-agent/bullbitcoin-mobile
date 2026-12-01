import 'package:secrets/storage.dart' show InstallationWideStores;

/// Whether the entries of the installation-wide stores are hidden (R3):
/// Exchange, Payjoin, RecoverBull, swaps, auto-swap, Ark and Silent Payments.
/// Each owning member refuses its own operations; this only hides entries.
class CheckInstallationWideStoresUsecase {
  final InstallationWideStores _installation;

  const CheckInstallationWideStoresUsecase(this._installation);

  Future<bool> execute() => _installation.off();
}
