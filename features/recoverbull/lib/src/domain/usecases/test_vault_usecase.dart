import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart' show VaultKey;

import '../entities/encrypted_vault.dart';
import '../entities/vault_context.dart';
import '../recoverbull_failure.dart';
import '../recoverbull_view_scope.dart';
import '../recoverbull_wallet_port.dart';
import '../repositories/vault_repository.dart';

final class TestVaultUsecase {
  final VaultRepository _vaults;
  final RecoverBullWalletPort _wallets;
  final RecoverBullViewScope _views;

  const TestVaultUsecase(this._vaults, this._wallets, this._views);

  Future<Result<VaultContext, RecoverBullFailure>> execute({
    required EncryptedVault vault,
    required VaultKey key,
    String passphrase = '',
  }) async {
    final RecoverBullView view;
    switch (await _views.current()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        view = value;
    }
    final VaultContext context;
    switch (await _wallets.currentDefault()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: null):
        return const Err(VaultWalletMissingFailure());
      case Ok(value: final value?):
        context = value;
    }
    // A seed outside the open view is absent, like a missing default.
    if (await view.requireSeed(context.fingerprint) case Err(:final failure)) {
      return view.deliver(Err(failure));
    }
    if (!view.isCurrent) return const Err(VaultContextChangedFailure());
    switch (await _vaults.fingerprint(vault, key, passphrase: passphrase)) {
      case Err(:final failure):
        return view.deliver(Err(failure));
      case Ok(:final value):
        if (value != context.fingerprint) {
          return view.deliver(const Err(VaultWalletMismatchFailure()));
        }
        // The result identifies the wallet actually checked, never a later
        // selection or an identity asserted in the vault's metadata.
        return view.deliver(Ok(context));
    }
  }
}
