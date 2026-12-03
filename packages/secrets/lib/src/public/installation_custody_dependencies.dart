import 'package:primitives/primitives.dart';

import 'custody_ports.dart';

/// Combines installation-wide dependency evidence before deferred deletion.
/// A null read means that its module could not provide an inventory.
final class InstallationCustodyDependencies implements CustodyDependencies {
  final Future<Result<Set<String>, Failure>> Function(Fingerprint)
  _walletsForSeed;
  final Future<CustodyHold>? Function(Fingerprint) _silent;
  final Future<CustodyHold>? Function(Set<String>) _swaps;
  final Future<Result<bool, Failure>>? Function(Set<String>) _payjoin;
  final Future<Result<bool, Failure>> Function(String)? Function() _arkFunding;
  final Future<bool> Function() _arkRemainsUnprovisioned;
  final Future<Result<bool, Failure>>? Function() _exchange;

  const InstallationCustodyDependencies({
    required this._walletsForSeed,
    required this._silent,
    required this._swaps,
    required this._payjoin,
    required this._arkFunding,
    required this._arkRemainsUnprovisioned,
    required this._exchange,
  });

  @override
  Future<CustodyHold> wallet(String walletId) => _wallets({walletId});

  @override
  Future<CustodyHold> seed(Fingerprint seed) async {
    final silent = await _silent(seed) ?? CustodyHold.unknown;
    if (silent != CustodyHold.none) return silent;
    return switch (await _walletsForSeed(seed)) {
      Ok(:final value) when value.isEmpty => _exchangeOrders(),
      Ok(:final value) => _wallets(value),
      Err() => CustodyHold.unknown,
    };
  }

  Future<CustodyHold> _wallets(Set<String> walletIds) async {
    final swaps = await _swaps(walletIds) ?? CustodyHold.unknown;
    if (swaps != CustodyHold.none) return swaps;
    final payjoin = _hold(await _payjoin(walletIds));
    if (payjoin != CustodyHold.none) return payjoin;
    final ark = await _ark(walletIds);
    return ark == CustodyHold.none ? _exchangeOrders() : ark;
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

  Future<CustodyHold> _exchangeOrders() async => _hold(await _exchange());

  static CustodyHold _hold(Result<bool, Failure>? result) => switch (result) {
    Ok(value: true) => CustodyHold.held,
    Ok(value: false) => CustodyHold.none,
    Err() || null => CustodyHold.unknown,
  };
}
