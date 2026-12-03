import 'package:primitives/primitives.dart';

import '../entities/backup_status.dart';
import '../entities/vault_context.dart';
import '../recoverbull_failure.dart';
import '../recoverbull_view_scope.dart';
import '../repositories/backup_metadata_repository.dart';

final class ReadBackupStatusUsecase {
  final BackupMetadataRepository? _metadata;
  final RecoverBullViewScope _views;
  final RecoverBullFailure unavailable;
  const ReadBackupStatusUsecase(this._metadata, this._views, this.unavailable);

  Future<Result<BackupStatus, RecoverBullFailure>> execute(
    VaultContext context,
  ) async {
    final metadata = _metadata;
    if (metadata == null) return Err(unavailable);
    final RecoverBullView view;
    switch (await _views.current()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        view = value;
    }
    return switch (await view.holdsSeed(context.fingerprint)) {
      Err(:final failure) => view.deliver(Err(failure)),
      // A seed outside the open view has no backup record to show.
      Ok(value: false) => view.deliver(const Ok(BackupStatus())),
      Ok(value: true) => view.deliver(await metadata.status(context)),
    };
  }
}
