import 'package:primitives/primitives.dart';

import '../entities/drive_file_metadata.dart';
import '../recoverbull_failure.dart';
import '../recoverbull_view_scope.dart';
import '../repositories/google_drive_repository.dart';

final class DeleteDriveVaultUsecase {
  final GoogleDriveRepository _drive;
  final RecoverBullViewScope _views;
  const DeleteDriveVaultUsecase(this._drive, this._views);
  Future<Result<void, RecoverBullFailure>> execute(
    DriveFileMetadata file,
  ) async {
    // Never trash a vault that may belong to a seed outside the open view.
    switch (await _views.viewHoldingAll()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: final view):
        if (!view.isCurrent) return const Err(VaultContextChangedFailure());
        return view.deliver(await _drive.trash(file));
    }
  }
}
