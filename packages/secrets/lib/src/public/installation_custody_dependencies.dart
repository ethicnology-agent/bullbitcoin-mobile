import 'package:primitives/primitives.dart';

import 'custody_ports.dart';

/// Combines installation-wide dependency evidence before deferred deletion.
/// A null read means that its module could not provide an inventory.
final class InstallationCustodyDependencies implements CustodyDependencies {
  final Future<Result<Set<String>, Failure>> Function(Fingerprint)
  _walletsForSeed;
  final Future<Result<Set<NetworkEnv>, Failure>> Function(Fingerprint)
  _networksForSeed;
  final Future<CustodyHold>? Function(Fingerprint) _silent;
  final Future<CustodyHold>? Function(Set<String>) _swaps;
  final Future<Result<bool, Failure>>? Function(Set<String>) _payjoin;
  final Future<Result<bool, Failure>> Function(String)? Function() _arkFunding;
  final Future<bool> Function() _arkRemainsUnprovisioned;
  final Future<Result<bool, Failure>>? Function(Set<NetworkEnv>) _exchange;

  const InstallationCustodyDependencies({
    required this._walletsForSeed,
    required this._networksForSeed,
    required this._silent,
    required this._swaps,
    required this._payjoin,
    required this._arkFunding,
    required this._arkRemainsUnprovisioned,
    required this._exchange,
  });

  @override
  Future<CustodyHold> wallet(String walletId, NetworkEnv network) async {
    final hold = await _wallets({walletId});
    return hold == CustodyHold.none ? _exchangeOrders({network}) : hold;
  }

  @override
  Future<CustodyHold> seed(Fingerprint seed) async {
    final silent = await _silent(seed) ?? CustodyHold.unknown;
    if (silent != CustodyHold.none) return silent;
    switch (await _walletsForSeed(seed)) {
      case Ok(:final value) when value.isNotEmpty:
        final hold = await _wallets(value);
        if (hold != CustodyHold.none) return hold;
      case Err():
        return CustodyHold.unknown;
      case Ok():
        break;
    }
    return switch (await _networksForSeed(seed)) {
      Ok(:final value) => _exchangeOrders(value),
      Err() => CustodyHold.unknown,
    };
  }

  Future<CustodyHold> _wallets(Set<String> walletIds) async {
    final swaps = await _swaps(walletIds) ?? CustodyHold.unknown;
    if (swaps != CustodyHold.none) return swaps;
    final payjoin = _hold(await _payjoin(walletIds));
    if (payjoin != CustodyHold.none) return payjoin;
    return _ark(walletIds);
  }

  Future<CustodyHold> _ark(Set<String> walletIds) async {
    final funding = _arkFunding();
    if (funding == null) {
      return await _arkRemainsUnprovisioned()
          ? CustodyHold.none
          : CustodyHold.unknown;
    }
    for (final id in walletIds) {
      final hold = _hold(await funding(id));
      if (hold != CustodyHold.none) return hold;
    }
    return CustodyHold.none;
  }

  Future<CustodyHold> _exchangeOrders(Set<NetworkEnv> networks) async =>
      _hold(await _exchange(networks));

  static CustodyHold _hold(Result<bool, Failure>? result) => switch (result) {
    Ok(value: true) => CustodyHold.held,
    Ok(value: false) => CustodyHold.none,
    Err() || null => CustodyHold.unknown,
  };
}
