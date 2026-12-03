import 'package:primitives/primitives.dart';

import '../entities/drive_file_metadata.dart';
import '../recoverbull_failure.dart';
import '../recoverbull_view_scope.dart';
import '../repositories/google_drive_repository.dart';

final class ListDriveVaultsUsecase {
  final GoogleDriveRepository _drive;
  final RecoverBullViewScope _view;
  const ListDriveVaultsUsecase(this._drive, this._view);
  Future<Result<List<DriveFileMetadata>, RecoverBullFailure>> execute() async {
    // Drive names no seed before a vault is opened, so its files are listed
    // only when every backup of the installation belongs to the active view.
    if (await _view.refuseUnattributed() case final refusal?) {
      return Err(refusal);
    }
    switch (await _drive.connect()) {
      case Err(:final failure):
        return Err(failure);
      case Ok():
        return _drive.fetchAllMetadata();
    }
  }
}
