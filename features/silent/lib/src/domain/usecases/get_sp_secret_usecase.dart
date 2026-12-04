import 'package:silent/src/domain/silent_failure.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';

typedef ReadSilentFingerprint = Future<Result<Fingerprint?, Failure>> Function(
  BitcoinNetwork network,
);

/// The secret a Silent Payments account is opened from: a new account takes
/// the default Bitcoin wallet of its own network, an existing one its owner.
///
/// A handle, never the words: `Secret.silentPaymentsAccount` hands the BIP39 seed to bwk
/// inside the package. Every failure carries fixed text, since this is the
/// seed path.
class GetSpSecretUsecase {
  final ReadSilentFingerprint _readDefaultFingerprint;
  final Secrets _secrets;

  GetSpSecretUsecase({
    required this._readDefaultFingerprint,
    required this._secrets,
  });

  /// The secret behind the default Bitcoin wallet of [network].
  @useResult
  Future<Result<Secret, SilentFailure>> execute(BitcoinNetwork network) async {
    switch (await defaultOwner(network)) {
      case Ok(value: final owner):
        return forOwner(owner, network);
      case Err(:final failure):
        return Err(failure);
    }
  }

  /// The fingerprint of the default Bitcoin wallet of [network], which a new
  /// account is opened from and recorded as owned by.
  @useResult
  Future<Result<Fingerprint, SilentFailure>> defaultOwner(
    BitcoinNetwork network,
  ) async {
    if (!NetworkCapabilities.supports(
      network,
      NetworkCapability.silentPayments,
    )) {
      return const Err(SilentUnsupportedNetwork());
    }
    // Mainnet and testnet defaults need not share a seed: the account must be
    // the one of the network it scans.
    final id = (await _readDefaultFingerprint(network))
        .fold((value) => value, (_) => null);
    if (id == null) {
      return const Err(SilentUnexpected('SP secret lookup failed'));
    }
    return Ok(id);
  }

  /// The secret of the seed that owns an existing account.
  @useResult
  Future<Result<Secret, SilentFailure>> forOwner(
    Fingerprint owner,
    BitcoinNetwork network,
  ) async {
    if (!NetworkCapabilities.supports(
      network,
      NetworkCapability.silentPayments,
    )) {
      return const Err(SilentUnsupportedNetwork());
    }
    switch (await _secrets.fetch(owner)) {
      case Ok(:final value):
        return Ok(value);
      case Err():
        return const Err(SilentUnexpected('SP secret lookup failed'));
    }
  }
}

/// Resolve the local Bitcoin default from the currently authorized view.
ReadSilentFingerprint readSilentDefaultFromInventory(
  WalletInventory inventory,
) => (network) async {
  if (network != BitcoinNetwork.mainnet && network != BitcoinNetwork.testnet) {
    return const Ok(null);
  }
  return switch (await inventory.walletsForNetwork(network)) {
    Ok(value: final selection) when selection.isComplete =>
      switch (selection.defaults.firstOrNull) {
        null => const Ok(null),
        WalletRegistration(masterFingerprint: final Fingerprint fingerprint) =>
          Ok(fingerprint),
        _ => const Err(UnreadableWalletFailure()),
      },
    Ok() => const Err(UnreadableWalletFailure()),
    Err(:final failure) => Err(failure),
  };
};
