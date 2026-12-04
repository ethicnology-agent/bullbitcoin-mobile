import 'package:primitives/primitives.dart';

import '../entities/vault_backup.dart';
import '../entities/vault_context.dart';
import '../entities/vault_passkey.dart';
import '../recoverbull_failure.dart';
import '../recoverbull_view_scope.dart';
import '../recoverbull_wallet_port.dart';
import '../repositories/vault_repository.dart';

final class CreateVaultUsecase {
  final VaultRepository _vaults;
  final RecoverBullWalletPort _wallets;
  final RecoverBullViewScope _views;

  const CreateVaultUsecase(this._vaults, this._wallets, this._views);

  Future<Result<VaultBackup, RecoverBullFailure>> execute({
    bool passphraseWarningAccepted = false,
  }) => _seal(passphraseWarningAccepted, _vaults.create);

  /// Seals a version 2 vault bound to [passkey]. The raw [backupId] was drawn
  /// before the ceremony, never from the mnemonic, and becomes the file id.
  /// The wallet and view checks stay exactly those of [execute].
  Future<Result<VaultBackup, RecoverBullFailure>> executeWithPasskey({
    required List<int> backupId,
    required VaultPasskey passkey,
    bool passphraseWarningAccepted = false,
  }) => _seal(
    passphraseWarningAccepted,
    (context) =>
        _vaults.createPasskey(context, backupId: backupId, passkey: passkey),
  );

  Future<Result<VaultBackup, RecoverBullFailure>> _seal(
    bool passphraseWarningAccepted,
    Future<Result<VaultBackup, RecoverBullFailure>> Function(VaultContext)
    create,
  ) async {
    final RecoverBullView view;
    switch (await _views.current()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        view = value;
    }
    switch (await _wallets.currentDefault()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: null):
        return const Err(VaultWalletMissingFailure());
      case Ok(value: final context?):
        // A seed outside the open view is absent, like a missing default.
        if (await view.requireSeed(context.fingerprint) case Err(
          :final failure,
        )) {
          return view.deliver(Err(failure));
        }
        if (context.hasPassphrase && !passphraseWarningAccepted) {
          return const Err(VaultPassphraseAcknowledgementFailure());
        }
        if (!view.isCurrent) return const Err(VaultContextChangedFailure());
        return view.deliver(await create(context));
    }
  }
}
