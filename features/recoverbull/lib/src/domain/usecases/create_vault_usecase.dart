import 'package:primitives/primitives.dart';

import '../entities/vault_backup.dart';
import '../recoverbull_failure.dart';
import '../recoverbull_view_scope.dart';
import '../recoverbull_wallet_port.dart';
import '../repositories/vault_repository.dart';

final class CreateVaultUsecase {
  final VaultRepository _vaults;
  final RecoverBullWalletPort _wallets;
  final RecoverBullViewScope _view;

  const CreateVaultUsecase(this._vaults, this._wallets, this._view);

  Future<Result<VaultBackup, RecoverBullFailure>> execute({
    bool passphraseWarningAccepted = false,
  }) async {
    switch (await _wallets.currentDefault()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: null):
        return const Err(VaultWalletMissingFailure());
      case Ok(value: final context?):
        // A seed outside the active view is absent, like a missing default.
        switch (await _view.holdsSeed(context.fingerprint)) {
          case Err(:final failure):
            return Err(failure);
          case Ok(value: false):
            return const Err(VaultWalletMissingFailure());
          case Ok(value: true):
        }
        if (context.hasPassphrase && !passphraseWarningAccepted) {
          return const Err(VaultPassphraseAcknowledgementFailure());
        }
        return _vaults.create(context);
    }
  }
}
