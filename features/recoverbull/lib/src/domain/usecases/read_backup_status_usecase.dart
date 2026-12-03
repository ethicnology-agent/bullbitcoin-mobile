import 'package:primitives/primitives.dart';

import '../entities/backup_status.dart';
import '../entities/vault_context.dart';
import '../recoverbull_failure.dart';
import '../recoverbull_view_scope.dart';
import '../repositories/backup_metadata_repository.dart';

final class ReadBackupStatusUsecase {
  final BackupMetadataRepository? _metadata;
  final RecoverBullViewScope _view;
  final RecoverBullFailure unavailable;
  const ReadBackupStatusUsecase(this._metadata, this._view, this.unavailable);

  Future<Result<BackupStatus, RecoverBullFailure>> execute(
    VaultContext context,
  ) async {
    final metadata = _metadata;
    if (metadata == null) return Err(unavailable);
    return switch (await _view.holdsSeed(context.fingerprint)) {
      Err(:final failure) => Err(failure),
      // A seed outside the active view has no backup record to show.
      Ok(value: false) => const Ok(BackupStatus()),
      Ok(value: true) => await metadata.status(context),
    };
  }
}
