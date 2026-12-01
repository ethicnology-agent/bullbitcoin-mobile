import 'package:bull_logs/src/domain/usecases/check_logs_export_usecase.dart';
import 'package:secrets/storage.dart' show InstallationWideStores;

/// Installation-wide stores that stay on, as in any installation without a PIN.
final class StoresOn implements InstallationWideStores {
  const StoresOn();

  @override
  Future<bool> off() async => false;

  @override
  Stream<bool> get changes => const Stream.empty();
}

const allowedExport = CheckLogsExportUsecase(StoresOn());
