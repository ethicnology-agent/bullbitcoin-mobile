import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:views/src/domain/entities/view_selection.dart';
import 'package:views/src/domain/entities/view_wallet.dart';
import 'package:views/src/domain/entities/wallet_unit.dart';
import 'package:views/src/domain/usecases/list_untested_seeds_usecase.dart';
import 'package:views/src/domain/usecases/list_wallet_units_usecase.dart';

import 'support/fake_views_port.dart';

void main() {
  test('wallets group per seed, each watch-only wallet on its own', () async {
    final port = FakeViewsPort();
    final units = (await ListWalletUnitsUsecase(port).execute()) as Ok;
    final list = units.value as List<WalletUnit>;
    expect(list.map((unit) => unit.key), [
      'secret:${seedA.hex}',
      'secret:${seedB.hex}',
      'wallet:w4',
    ]);
    expect(list.first.wallets.map((wallet) => wallet.id), ['w1', 'w2']);
  });

  test('a passphrase seed is another fingerprint, so another unit', () {
    final passphrase = Fingerprint('0badc0de');
    final units = WalletUnit.group([
      ViewWallet(
        id: 'a',
        label: null,
        network: BitcoinNetwork.mainnet,
        secret: seedA,
      ),
      ViewWallet(
        id: 'b',
        label: null,
        network: BitcoinNetwork.mainnet,
        secret: passphrase,
      ),
      const ViewWallet(
        id: 'c',
        label: null,
        network: BitcoinNetwork.mainnet,
        secret: null,
      ),
      const ViewWallet(
        id: 'd',
        label: null,
        network: BitcoinNetwork.mainnet,
        secret: null,
      ),
    ]);
    expect(units, hasLength(4));
  });

  test('the selection names seeds and watch-only wallets and counts both', () {
    final units = WalletUnit.group(FakeViewsPort().walletList);
    final selection = ViewSelection([units[0], units[2]]);
    expect(selection.secrets, {seedA});
    expect(selection.publicWallets, {'w4'});
    expect(selection.walletCount, 3);
    expect(selection.seedCount, 1);
  });

  test('untested seeds keep only those of the view in use', () async {
    final port = FakeViewsPort()..unbacked = [seedB, Fingerprint('0badc0de')];
    final units = WalletUnit.group(port.walletList);
    final result = await ListUntestedSeedsUsecase(port).execute(units);
    expect((result as Ok).value, {seedB});
    final none = await ListUntestedSeedsUsecase(port).execute([units.last]);
    expect((none as Ok).value, isEmpty);
    expect(port.calls, hasLength(1));
  });
}
