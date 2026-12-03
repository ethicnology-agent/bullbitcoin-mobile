import 'package:primitives/primitives.dart';

import '../entities/drive_file_metadata.dart';
import '../recoverbull_failure.dart';
import '../recoverbull_view_scope.dart';
import '../repositories/google_drive_repository.dart';

final class DeleteDriveVaultUsecase {
  final GoogleDriveRepository _drive;
  final RecoverBullViewScope _view;
  const DeleteDriveVaultUsecase(this._drive, this._view);
  Future<Result<void, RecoverBullFailure>> execute(
    DriveFileMetadata file,
  ) async {
    // Never trash a vault that may belong to a seed outside the active view.
    if (await _view.refuseUnattributed() case final refusal?) {
      return Err(refusal);
    }
    return _drive.trash(file);
  }
}
