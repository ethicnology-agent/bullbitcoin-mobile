import 'package:drift/drift.dart';

/// The legacy settings rows belong to the view holding every legacy wallet.
// TODO(mirage): use the default view id published by secrets.
const legacyAutoSwapView = 'all';

@DataClassName('AutoSwapRow')
@TableIndex(
  name: 'auto_swap_network_view',
  unique: true,
  columns: {#network, #viewId},
)
class AutoSwap extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// Liquid-network-qualified settings key (`NetworkPersistenceCode`). An
  /// autoswap moves L-BTC to BTC, so its identity is the Liquid network.
  TextColumn get network => text()();

  /// The wallet view that owns these settings: each view reads and writes
  /// only its own row per network. Imported and seeded rows take the legacy
  /// view.
  TextColumn get viewId =>
      text().withDefault(const Constant(legacyAutoSwapView))();

  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  IntColumn get balanceThresholdSats => integer()();
  IntColumn get triggerBalanceSats => integer()();
  RealColumn get feeThresholdPercent => real()();
  BoolColumn get blockTillNextExecution =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get alwaysBlock => boolean().withDefault(const Constant(false))();
  TextColumn get recipientWalletId => text().nullable()();
  BoolColumn get showWarning => boolean().withDefault(const Constant(true))();
}
