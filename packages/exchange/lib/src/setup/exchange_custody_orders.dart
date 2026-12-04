import 'package:bbx_api/bbx_api.dart';
import 'package:primitives/primitives.dart';

import '../data/pending_orders.dart';
import '../data/storage/exchange_credential_storage.dart';
import '../data/stored_exchange_credentials.dart';
import '../domain/exchange_defaults.dart';
import '../domain/exchange_environment.dart';
import '../domain/exchange_failure.dart';

/// Pending order evidence for physical custody deletion. The exchange does
/// not supply local wallet IDs, so a pending order keeps custody.
final class ExchangeCustodyOrders {
  final Map<ExchangeEnvironment, PendingOrders> _inventories;

  const ExchangeCustodyOrders._(this._inventories);

  factory ExchangeCustodyOrders.open(
    ExchangeCredentialStorage storage, {
    OpenInventoryClient? openClient,
  }) {
    final credentials = StoredExchangeCredentials(storage: storage);
    return ExchangeCustodyOrders._({
      for (final environment in ExchangeEnvironment.values)
        environment: PendingOrders(
          readSession: () async {
            final testnet = environment == ExchangeEnvironment.testnet;
            final credential = await credentials.readCustodyApiKey(
              isTestnet: testnet,
            );
            final endpoint = Uri.parse(
              testnet
                  ? ExchangeDefaults.bbApiTestUrl
                  : ExchangeDefaults.bbApiUrl,
            );
            return credential.map(
              (key) => key == null
                  ? null
                  : (
                      endpoint: endpoint,
                      environment: environment,
                      epoch: 0,
                      apiKey: key,
                    ),
            );
          },
          openClient:
              openClient ??
              (endpoint, readKey) => Bbx.open(
                endpoint: endpoint.toString(),
                readActiveApiKey: readKey,
                timeouts: BbxTimeouts.standard,
              ),
        ),
    });
  }

  /// Checks only backends serving the recorded wallet networks. An empty
  /// set means no network could be attributed, so both backends are checked.
  Future<Result<bool, ExchangeFailure>> hasPendingOrders([
    Set<NetworkEnv> networks = const {},
  ]) => hasPendingCustodyOrders(
    networks.isEmpty
        ? _inventories.values
        : _inventories.entries
              .where(
                (entry) => networks.contains(switch (entry.key) {
                  ExchangeEnvironment.mainnet => NetworkEnv.mainnet,
                  ExchangeEnvironment.testnet => NetworkEnv.testnet,
                }),
              )
              .map((entry) => entry.value),
  );
}
