import 'package:primitives/primitives.dart';

import '../entities/drive_file_metadata.dart';
import '../entities/encrypted_vault.dart';
import '../recoverbull_failure.dart';
import '../recoverbull_view_scope.dart';
import '../repositories/google_drive_repository.dart';

final class ReadDriveVaultUsecase {
  final GoogleDriveRepository _drive;
  final RecoverBullViewScope _views;
  const ReadDriveVaultUsecase(this._drive, this._views);
  Future<Result<EncryptedVault, RecoverBullFailure>> execute(
    DriveFileMetadata file,
  ) async {
    switch (await _views.viewHoldingAll()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: final view):
        return view.deliver(await _drive.fetchVault(file));
    }
  }
}
