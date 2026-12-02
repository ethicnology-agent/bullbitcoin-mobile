import 'package:primitives/primitives.dart';

import '../entities/linked_account.dart';
import '../entities/view_wallet.dart';
import '../entities/wallet_unit.dart';
import '../views_failure.dart';
import '../views_port.dart';

/// The wallets of the view in use, grouped into the units a new view takes,
/// each seed with the accounts the host derives from it outside the inventory.
///
/// Those accounts live in installation-wide stores, which the security model
/// (R3) turns off once views have a PIN: they are listed only while the view
/// in use has none, and only under a seed this view holds.
final class ListWalletUnitsUsecase {
  final ViewsPort _port;
  final Map<LinkedAccountKind, SeedsSource> _linkedSources;

  const ListWalletUnitsUsecase(this._port, [this._linkedSources = const {}]);

  Future<Result<List<WalletUnit>, ViewsFailure>> execute() async {
    final List<ViewWallet> wallets;
    switch (await _port.wallets()) {
      case Ok(:final value):
        wallets = value;
      case Err(:final failure):
        return Err(failure);
    }
    final units = WalletUnit.group(wallets);
    final linked = await _linked();
    if (linked.isEmpty) return Ok(units);
    return Ok(
      List.unmodifiable([
        for (final unit in units)
          switch (unit) {
            SeedUnit(:final secret) => unit.withLinked([
              for (final account in linked)
                if (account.parent == secret) account,
            ]),
            WatchOnlyUnit() => unit,
          },
      ]),
    );
  }

  /// One account per kind and seed: several Ark accounts of one seed are one
  /// row. A feature not mounted, or whose read fails, contributes nothing.
  Future<List<LinkedAccount>> _linked() async {
    if (_linkedSources.isEmpty) return const [];
    final active = _port.views.where((view) => view.id == _port.active);
    if (active.isEmpty || active.first.isProtected) return const [];
    final linked = <LinkedAccount>[];
    for (final MapEntry(key: kind, value: source) in _linkedSources.entries) {
      final read = source();
      if (read == null) continue;
      if (await read() case Ok(:final value)) {
        linked.addAll([
          for (final parent in value.toSet())
            LinkedAccount(parent: parent, kind: kind),
        ]);
      }
    }
    return linked;
  }
}
