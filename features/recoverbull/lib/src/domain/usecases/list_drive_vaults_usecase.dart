import 'package:primitives/primitives.dart';

import '../entities/drive_file_metadata.dart';
import '../recoverbull_failure.dart';
import '../recoverbull_view_scope.dart';
import '../repositories/google_drive_repository.dart';

final class ListDriveVaultsUsecase {
  final GoogleDriveRepository _drive;
  final RecoverBullViewScope _views;
  const ListDriveVaultsUsecase(this._drive, this._views);
  Future<Result<List<DriveFileMetadata>, RecoverBullFailure>> execute() async {
    // Drive names no seed before a vault is opened, so its files are listed
    // only when every backup of the installation belongs to the open view.
    final RecoverBullView view;
    switch (await _views.viewHoldingAll()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        view = value;
    }
    switch (await _drive.connect()) {
      case Err(:final failure):
        return Err(failure);
      case Ok():
        return view.deliver(await _drive.fetchAllMetadata());
    }
  }
}
