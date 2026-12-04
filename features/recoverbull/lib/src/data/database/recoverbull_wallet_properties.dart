import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart';

import 'recoverbull_wallet_backups.dart';

/// The backup facts of each wallet in the one RecoverBull store every network
/// shares.
final class RecoverBullWalletProperties implements WalletPropertyStore {
  final RecoverBullWalletBackups _backups;

  const RecoverBullWalletProperties({required this._backups});

  /// A new wallet starts without tested backup evidence. A matching shared
  /// record retains its evidence when the custody coordinator requests it.
  @override
  Future<Result<void, Failure>> prepareWallet(
    WalletPropertyDraft wallet,
  ) async => (await _backups.prepare(
    (
      walletId: wallet.id,
      secretFingerprint: wallet.secretFingerprint?.hex,
      encryptedVaultTested: false,
      physicalBackupTested: false,
      latestEncryptedBackup: null,
      latestPhysicalBackup: null,
    ),
    preserveVerified: wallet.preserveVerifiedEvidence,
  )).mapErr((failure) => failure);
}
