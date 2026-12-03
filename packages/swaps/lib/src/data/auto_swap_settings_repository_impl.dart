import 'package:drift/drift.dart';
import 'package:primitives/primitives.dart'
    show Err, LiquidNetwork, NetworkPersistenceCode, Ok, Result;

import '../domain/auto_swap_settings_repository.dart';
import '../domain/entities/auto_swap.dart';
import '../domain/entities/swap_failure.dart';
import 'db/boltz_swaps_database.dart'
    show $AutoSwapTable, AutoSwapCompanion, BoltzSwapsDatabase;

/// The settings a fresh installation seeds for each network it seeds. A view
/// with no row of its own reads exactly these, so a new view cannot be told
/// apart from a fresh installation.
const freshInstallAutoSwap = AutoSwap(
  balanceThresholdSats: 250000,
  triggerBalanceSats: 500000,
  feeThresholdPercent: 1,
);

/// The Liquid networks a fresh installation seeds, with their row ids.
const freshInstallAutoSwapRows = [
  (1, LiquidNetwork.mainnet),
  (2, LiquidNetwork.testnet),
];

/// Seeds a fresh installation's rows, owned by the legacy view.
Future<void> seedFreshInstallAutoSwap(BoltzSwapsDatabase database) async {
  const seed = freshInstallAutoSwap;
  for (final (id, network) in freshInstallAutoSwapRows) {
    await database
        .into(database.autoSwap)
        .insert(
          AutoSwapCompanion.insert(
            id: Value(id),
            network: network.persistenceCode,
            enabled: Value(seed.enabled),
            balanceThresholdSats: seed.balanceThresholdSats,
            triggerBalanceSats: seed.triggerBalanceSats,
            feeThresholdPercent: seed.feeThresholdPercent,
            blockTillNextExecution: Value(seed.blockTillNextExecution),
            alwaysBlock: Value(seed.alwaysBlock),
            recipientWalletId: Value(seed.recipientWalletId),
            showWarning: Value(seed.showWarning),
          ),
        );
  }
}

/// Reads and writes autoswap settings under the Liquid network they apply to
/// and the wallet view that owns them.
///
/// The published rows 1 and 2 (mainnet, testnet) are migrated to
/// `liquidMainnet` / `liquidTestnet` by the cutover; this repository never
/// reads another network's settings, including for Regtest.
class AutoSwapSettingsRepositoryImpl implements AutoSwapSettingsRepository {
  final BoltzSwapsDatabase _database;

  AutoSwapSettingsRepositoryImpl(this._database);

  @override
  Future<Result<AutoSwap, SwapsFailure>> getAutoSwapParams(
    LiquidNetwork network, {
    required String view,
  }) => _guard(() async {
    final row = await (_database.select(
      _database.autoSwap,
    )..where(_key(network.persistenceCode, view))).getSingleOrNull();
    // A view with no row yet reads what a fresh installation seeds for this
    // network, and an unseeded network (Regtest) starts disabled: no row ever
    // inherits another row's consent, recipient or blocking flags.
    return row == null
        ? _seeded(network)
        : AutoSwap(
            enabled: row.enabled,
            balanceThresholdSats: row.balanceThresholdSats,
            triggerBalanceSats: row.triggerBalanceSats,
            feeThresholdPercent: row.feeThresholdPercent,
            blockTillNextExecution: row.blockTillNextExecution,
            alwaysBlock: row.alwaysBlock,
            recipientWalletId: row.recipientWalletId,
            showWarning: row.showWarning,
          );
  });

  @override
  Future<Result<void, SwapsFailure>> updateAutoSwapParams(
    LiquidNetwork network,
    AutoSwap params, {
    required String view,
  }) => _guard(() async {
    final code = network.persistenceCode;
    await _database.transaction(() async {
      final existing = await (_database.select(
        _database.autoSwap,
      )..where(_key(code, view))).getSingleOrNull();
      final companion = AutoSwapCompanion(
        id: existing == null ? const Value.absent() : Value(existing.id),
        network: Value(code),
        viewId: Value(view),
        enabled: Value(params.enabled),
        balanceThresholdSats: Value(params.balanceThresholdSats),
        triggerBalanceSats: Value(params.triggerBalanceSats),
        feeThresholdPercent: Value(params.feeThresholdPercent),
        blockTillNextExecution: Value(params.blockTillNextExecution),
        alwaysBlock: Value(params.alwaysBlock),
        recipientWalletId: Value(params.recipientWalletId),
        showWarning: Value(params.showWarning),
      );
      if (existing == null) {
        await _database.into(_database.autoSwap).insert(companion);
      } else {
        await (_database.update(
          _database.autoSwap,
        )..where(_key(code, view))).write(companion);
      }
    });
  });

  /// The one boundary where a database error becomes a modeled failure.
  static Future<Result<T, SwapsFailure>> _guard<T>(
    Future<T> Function() read,
  ) async {
    try {
      return Ok(await read());
    } on Exception catch (error) {
      return Err(SwapsStorageFailure(error.runtimeType.toString()));
    }
  }

  static AutoSwap _seeded(LiquidNetwork network) =>
      freshInstallAutoSwapRows.any((row) => row.$2 == network)
      ? freshInstallAutoSwap
      : const AutoSwap(enabled: false);

  static Expression<bool> Function($AutoSwapTable) _key(
    String network,
    String view,
  ) =>
      (table) => table.network.equals(network) & table.viewId.equals(view);
}
