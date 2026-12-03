import 'package:primitives/primitives.dart';

import '../entities/drive_file_metadata.dart';
import '../entities/encrypted_vault.dart';
import '../recoverbull_failure.dart';
import '../recoverbull_view_scope.dart';
import '../repositories/google_drive_repository.dart';

final class ReadDriveVaultUsecase {
  final GoogleDriveRepository _drive;
  final RecoverBullViewScope _view;
  const ReadDriveVaultUsecase(this._drive, this._view);
  Future<Result<EncryptedVault, RecoverBullFailure>> execute(
    DriveFileMetadata file,
  ) async {
    if (await _view.refuseUnattributed() case final refusal?) {
      return Err(refusal);
    }
    return _drive.fetchVault(file);
  }
}
