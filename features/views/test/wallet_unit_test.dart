import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:views/src/domain/entities/view_selection.dart';
import 'package:views/src/domain/entities/view_wallet.dart';
import 'package:views/src/domain/entities/wallet_unit.dart';

void main() {
  test(
    'groups seed wallets and keeps passphrase and watch-only units apart',
    () {
      final seed = Fingerprint('12345678');
      final passphrase = Fingerprint('0badc0de');
      ViewWallet wallet(String id, Fingerprint? secret) => ViewWallet(
        id: id,
        label: null,
        network: BitcoinNetwork.mainnet,
        secret: secret,
      );
      final units = WalletUnit.group([
        wallet('bitcoin', seed),
        wallet('liquid', seed),
        wallet('passphrase', passphrase),
        wallet('watch1', null),
        wallet('watch2', null),
      ]);
      expect(units, hasLength(4));
      expect(units.first.wallets.map((wallet) => wallet.id), [
        'bitcoin',
        'liquid',
      ]);
      final selection = ViewSelection([units.first, units[2]]);
      expect(selection.secrets, {seed});
      expect(selection.publicWallets, {'watch1'});
      expect(selection.walletCount, 3);
      expect(selection.seedCount, 1);
    },
  );
}
