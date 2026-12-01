import 'package:secrets/storage.dart' show InstallationWideStores;
import 'package:settings/src/domain/usecases/check_installation_wide_stores_usecase.dart';

/// Installation-wide stores answering [off], as a fixed test double.
final class FixedInstallationWideStores implements InstallationWideStores {
  final bool _off;

  const FixedInstallationWideStores({this._off = false});

  @override
  Future<bool> off() async => _off;
}

/// The check of an installation without a PIN.
const storesOnCheck = CheckInstallationWideStoresUsecase(
  FixedInstallationWideStores(),
);
