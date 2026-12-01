import 'package:secrets/testing.dart' show FixedInstallationWideStores;
import 'package:settings/src/domain/usecases/check_installation_wide_stores_usecase.dart';

/// The check of an installation without a PIN.
const storesOnCheck = CheckInstallationWideStoresUsecase(
  FixedInstallationWideStores(),
);
