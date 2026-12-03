import 'package:secrets/custody.dart';
import 'package:all_seed_view/src/domain/all_seed_view_failure.dart';
import 'package:bull_logger/bull_logger.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';

/// Lets the view in use go of a stored secret — unless a wallet of this view still uses it.
///
/// Refusals come only from what this view can see: one of its wallets, a missing or unreadable tested backup. Whether another view holds the seed never changes the outcome; the custody coordinator deletes the words once nothing holds them.
class DeleteSecretUsecase {
  final Secrets _secrets;
  final SeedReferences _seedReferences;

  const DeleteSecretUsecase({
    required this._secrets,
    required this._seedReferences,
  });

  @useResult
  Future<Result<void, AllSeedViewFailure>> execute(Fingerprint id) async {
    final session = _secrets.foregroundSession.capture();
    if (session == null) {
      return const Err(AllSeedViewDeleteFailure('could not verify wallets'));
    }
    final result = await _seedReferences.releaseSeed(
      _secrets,
      id,
      session: session,
    );
    switch (result) {
      // Only a wallet that signs locally holds this seed; a watch-only wallet
      // with the same origin fingerprint does not, whatever its spelling.
      // Same rule as DeleteWalletUsecase and ImportWalletUsecase.
      case Err(failure: ParentCustodyReferencedFailure()):
        log.warning('Seed delete refused reason=referenced');
        return const Err(
          AllSeedViewDeleteFailure('a wallet still uses this secret'),
        );
      case Err(failure: ParentCustodyMetadataFailure()):
        log.warning('Seed delete refused reason=custody_metadata');
        return const Err(AllSeedViewCustodyMetadataFailure());
      case Err(failure: ParentCustodyBackupRequiredFailure()):
        // Without a tested backup the words exist nowhere else: refuse rather
        // than destroy the only copy.
        log.warning('Seed delete refused reason=backup_required');
        return const Err(
          AllSeedViewDeleteFailure('a tested backup is required to delete it'),
        );
      case Err(failure: ParentCustodyBackupUnavailableFailure()):
        // Unknown is not absent: a backup that could not be read may exist.
        log.warning('Seed delete refused reason=backup_unavailable');
        return const Err(
          AllSeedViewDeleteFailure('could not read the backup state'),
        );
      case Err(failure: ParentCustodyDeletionFailure()):
        log.warning('Seed delete incomplete reason=custody_state');
        return const Err(AllSeedViewDeleteFailure('could not finish deletion'));
      case Err():
        // An unreadable wallet list refuses the deletion rather than
        // assuming no wallet uses the secret — deleting key material on a
        // failed read is unrecoverable.
        log.warning('Seed delete refused reason=references_unavailable');
        return const Err(AllSeedViewDeleteFailure('could not verify wallets'));
      case Ok():
        log.fine('Seed released source=manual');
        return const Ok(null);
    }
  }
}
