import 'package:primitives/primitives.dart';

import 'linked_account.dart';
import 'view_wallet.dart';

/// What is selected together for a new view: every wallet of one seed, or
/// one watch-only wallet. A different BIP39 passphrase is a different seed,
/// so it is a different unit.
sealed class WalletUnit {
  const WalletUnit();

  /// Stable across reloads, for the selection.
  String get key;

  List<ViewWallet> get wallets;

  /// Groups [wallets] by seed, each watch-only wallet on its own, in the order
  /// the wallets come.
  static List<WalletUnit> group(Iterable<ViewWallet> wallets) {
    final order = <String>[];
    final members = <String, List<ViewWallet>>{};
    for (final wallet in wallets) {
      final key = switch (wallet.secret) {
        final secret? => 'secret:${secret.hex}',
        null => 'wallet:${wallet.id}',
      };
      if (!members.containsKey(key)) order.add(key);
      (members[key] ??= []).add(wallet);
    }
    return List.unmodifiable([
      for (final key in order)
        if (members[key] case final group?)
          switch (group.first.secret) {
            final secret? => SeedUnit(secret, List.unmodifiable(group)),
            null => WatchOnlyUnit(group.first),
          },
    ]);
  }
}

/// Every wallet of one seed: Bitcoin and Liquid go together.
final class SeedUnit extends WalletUnit {
  final Fingerprint secret;

  @override
  final List<ViewWallet> wallets;

  /// Accounts derived from this seed outside the inventory, which go with it.
  final List<LinkedAccount> linked;

  const SeedUnit(this.secret, this.wallets, {this.linked = const []});

  SeedUnit withLinked(List<LinkedAccount> linked) =>
      SeedUnit(secret, wallets, linked: List.unmodifiable(linked));

  @override
  String get key => 'secret:${secret.hex}';
}

/// One watch-only or hardware wallet, which no seed in the app signs for.
final class WatchOnlyUnit extends WalletUnit {
  final ViewWallet wallet;

  const WatchOnlyUnit(this.wallet);

  @override
  String get key => 'wallet:${wallet.id}';

  @override
  List<ViewWallet> get wallets => [wallet];
}
