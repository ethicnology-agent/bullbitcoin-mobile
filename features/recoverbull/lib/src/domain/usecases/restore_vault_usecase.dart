import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart' show VaultKey;

import '../entities/encrypted_vault.dart';
import '../entities/vault_context.dart';
import '../entities/vault_recovery.dart';
import '../recoverbull_failure.dart';
import '../recoverbull_view_scope.dart';
import '../recoverbull_wallet_port.dart';
import '../repositories/vault_repository.dart';

final class RestoreVaultUsecase {
  final VaultRepository _vaults;
  final RecoverBullWalletPort _wallets;
  final RecoverBullViewScope _views;

  /// The view each pending wallet creation belongs to: a retry writes only
  /// while the view its import landed in is still open.
  final _importedIn = Expando<RecoverBullView>();

  RestoreVaultUsecase(this._vaults, this._wallets, this._views);

  Future<Result<VaultRecovery, RecoverBullFailure>> execute({
    required EncryptedVault vault,
    required VaultKey key,
    required BitcoinNetwork network,
    required bool Function() cancelled,
    String passphrase = '',
    bool allowUnverified = false,
  }) async {
    if (cancelled()) return const Err(VaultCancelledFailure());
    // The import and the wallets it needs land in the view open now.
    final RecoverBullView view;
    switch (await _views.current()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        view = value;
    }
    if (!view.isCurrent) return const Err(VaultContextChangedFailure());
    // Once this call begins, cancellation cannot undo a keystore import.
    // Finish accounting for it; the presenter suppresses late callbacks.
    switch (await _vaults.restore(
      vault,
      key,
      passphrase: passphrase,
      allowUnverified: allowUnverified,
    )) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        // Another view is open now: it neither gets wallets nor learns of
        // the import, which stays with the view it landed in.
        if (!view.isCurrent) return const Err(VaultContextChangedFailure());
        return Ok(await _createWallets(value, network, view));
    }
  }

  /// Creates the wallets of a secret already imported, after a failed first try.
  ///
  /// A recovery this use case reported writes only in the view its import
  /// landed in, never in a view opened since. One it did not report (a
  /// completion restored from elsewhere) is bound to the view open now.
  Future<VaultRecovery> retryWallets(VaultRecoveryNeedsWallets recovery) async {
    var view = _importedIn[recovery];
    if (view == null) {
      switch (await _views.current()) {
        case Err(:final failure):
          return _pending(
            recovery.importedSecret,
            failure,
            recovery.network,
            null,
          );
        case Ok(:final value):
          view = value;
      }
    }
    return _createWallets(recovery.importedSecret, recovery.network, view);
  }

  VaultRecovery _pending(
    Fingerprint secret,
    RecoverBullFailure failure,
    BitcoinNetwork network,
    RecoverBullView? view,
  ) {
    final pending = VaultRecoveryNeedsWallets(
      secret,
      failure,
      network: network,
    );
    if (view != null) _importedIn[pending] = view;
    return pending;
  }

  Future<VaultRecovery> _createWallets(
    Fingerprint secret,
    BitcoinNetwork network,
    RecoverBullView view,
  ) async {
    if (!view.isCurrent) {
      return _pending(
        secret,
        const VaultContextChangedFailure(),
        network,
        view,
      );
    }
    final requested = VaultContext(fingerprint: secret, network: network);
    switch (await _wallets.restoreDefaults(requested)) {
      case Err(:final failure):
        return _pending(secret, failure, network, view);
      case Ok(value: final restored):
        if (!restored.matches(requested)) {
          return _pending(
            secret,
            const VaultContextChangedFailure(),
            network,
            view,
          );
        }
        // Report success only while the import's view is still open and is
        // seen to hold the seed.
        if (!view.isCurrent) {
          return _pending(
            secret,
            const VaultContextChangedFailure(),
            network,
            view,
          );
        }
        return switch (await view.holdsSeed(restored.fingerprint)) {
          Ok(value: true) => VaultRecovered(restored),
          Ok(value: false) => _pending(
            secret,
            const VaultWalletMissingFailure(),
            network,
            view,
          ),
          Err(:final failure) => _pending(secret, failure, network, view),
        };
    }
  }
}
