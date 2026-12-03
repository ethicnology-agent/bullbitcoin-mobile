import 'package:primitives/primitives.dart';

import 'wallet_unit.dart';

/// The units chosen for a new view.
final class ViewSelection {
  final List<WalletUnit> units;

  ViewSelection(Iterable<WalletUnit> units) : units = List.unmodifiable(units);

  /// The seeds the new view holds, with every wallet derived from them.
  Set<Fingerprint> get secrets => {
    for (final unit in units)
      if (unit is SeedUnit) unit.secret,
  };

  /// The watch-only wallets the new view holds, by id.
  Set<String> get publicWallets => {
    for (final unit in units)
      if (unit is WatchOnlyUnit) unit.wallet.id,
  };

  int get walletCount =>
      units.fold(0, (count, unit) => count + unit.wallets.length);

  int get seedCount => secrets.length;

  bool get isEmpty => units.isEmpty;
}
