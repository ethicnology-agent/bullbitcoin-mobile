import 'package:bull_ark/ark_wallet_setup.dart';
import 'package:bull_payjoin/bull_payjoin.dart';
import 'package:bull_payjoin/setup.dart';
import 'package:exchange/setup.dart' show ExchangeCustodyOrders;
import 'package:get_it/get_it.dart';
import 'package:secrets/custody.dart';
import 'package:secrets/storage.dart';
import 'package:silent/setup.dart';
import 'package:swaps/order_swaps.dart';
import 'package:swaps/swaps.dart';

CustodyDependencies custodyDependencies(GetIt services) =>
    InstallationCustodyDependencies(
      walletsForSeed: services<SecretsInventory>().recoveryWalletIdsForSeed,
      networksForSeed: services<SecretsInventory>().recoveryNetworksForSeed,
      silent: (seed) =>
          services.maybeGet<SilentFeature>()?.seedDeletionHold(seed),
      swaps: (walletIds) {
        final swaps = services.maybeGet<Swaps>();
        final orders = services.maybeGet<OrderSwaps>();
        return swaps == null || orders == null
            ? null
            : swaps.installationDeletionHold(orders, walletIds);
      },
      payjoin: (walletIds) => services
          .maybeGet<PayjoinLifecycle>()
          ?.payjoin
          .sessions
          .hasWalletDeletionDependency(walletIds),
      arkFunding: () =>
          services.maybeGet<SqliteArkFundingReservations>()?.holdsSourceWallet,
      arkRemainsUnprovisioned: () =>
          services<ArkInstallationState>().remainsUnprovisioned(),
      exchange: (networks) => services
          .maybeGet<ExchangeCustodyOrders>()
          ?.hasPendingOrders(networks),
    );
