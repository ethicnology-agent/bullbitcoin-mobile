import 'package:bull_ark/ark_wallet_setup.dart';
import 'package:bull_payjoin/bull_payjoin.dart';
import 'package:get_it/get_it.dart';
import 'package:exchange/setup.dart' show ExchangeCustodyOrders;
import 'package:primitives/primitives.dart';
import 'package:secrets/custody.dart';
import 'package:secrets/storage.dart';
import 'package:silent/setup.dart';
import 'package:swaps/order_swaps.dart';
import 'package:swaps/swaps.dart';

/// Composes the installation-owned custody decisions used by deferred deletion.
final class AppCustodyDependencies implements CustodyDependencies {
  final GetIt _services;

  const AppCustodyDependencies(this._services);

  @override
  Future<CustodyHold> wallet(String walletId) => _wallets({walletId});

  @override
  Future<CustodyHold> seed(Fingerprint seed) async {
    if (!_services.isRegistered<SilentFeature>()) return CustodyHold.unknown;
    final silent = await _services<SilentFeature>().seedDeletionHold(seed);
    if (silent != CustodyHold.none) return silent;
    // The Ark account registry and the funding journal are already registered
    // as independent seed reference owners by the composition.
    final wallets = await _services<SecretsInventory>()
        .recoveryWalletIdsForSeed(seed);
    return switch (wallets) {
      Ok(:final value) when value.isEmpty => _exchangeOrders(),
      Ok(:final value) => _wallets(value),
      Err() => CustodyHold.unknown,
    };
  }

  Future<CustodyHold> _wallets(Set<String> walletIds) async {
    if (!_services.isRegistered<Swaps>() ||
        !_services.isRegistered<OrderSwaps>() ||
        !_services.isRegistered<PayjoinLifecycle>()) {
      return CustodyHold.unknown;
    }
    final swaps = await _services<Swaps>().installationDeletionHold(
      _services<OrderSwaps>(),
      walletIds,
    );
    if (swaps != CustodyHold.none) return swaps;
    final payjoin = await _services<PayjoinLifecycle>().payjoin.sessions
        .walletDeletionHold(walletIds);
    switch (payjoin) {
      case PayjoinWalletHold.held:
        return CustodyHold.held;
      case PayjoinWalletHold.unknown:
        return CustodyHold.unknown;
      case PayjoinWalletHold.none:
        break;
    }
    final ark = await _arkFunding(walletIds);
    return ark == CustodyHold.none ? _exchangeOrders() : ark;
  }

  Future<CustodyHold> _exchangeOrders() async {
    if (!_services.isRegistered<ExchangeCustodyOrders>()) {
      return CustodyHold.unknown;
    }
    return switch (await _services<ExchangeCustodyOrders>()
        .hasPendingOrders()) {
      Ok(value: true) => CustodyHold.held,
      Ok(value: false) => CustodyHold.none,
      Err() => CustodyHold.unknown,
    };
  }

  Future<CustodyHold> _arkFunding(Set<String> walletIds) async {
    if (!_services.isRegistered<SqliteArkFundingReservations>()) {
      return await _services<ArkInstallationState>().remainsUnprovisioned()
          ? CustodyHold.none
          : CustodyHold.unknown;
    }
    final funding = _services<SqliteArkFundingReservations>();
    for (final id in walletIds) {
      switch (await funding.holdsSourceWallet(id)) {
        case Ok(value: true):
          return CustodyHold.held;
        case Ok():
          break;
        case Err():
          return CustodyHold.unknown;
      }
    }
    return CustodyHold.none;
  }
}
