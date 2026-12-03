import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'captured scope separates absence, storage failure, and revocation',
    () async {
      final fixture = await ViewFixture.create();
      addTearDown(fixture.close);
      final authority = SessionAuthority();
      final inventory = ok(
        await SecretsInventory.open(
          file: fixture.file,
          admission: fixture.admission,
          authority: authority,
        ),
      );
      addTearDown(inventory.close);
      final wallet = viewWallet('visible');
      ok(await inventory.registerProvedWalletForTesting(wallet));
      final first = inventory.viewScope.capture();
      if (first == null) fail('Expected an open view');
      expect(ok(await first.isSoleView()), isTrue);
      final hidden = viewWallet('hidden');
      await inventory.insertWalletInViewForTesting(
        view: 'other',
        wallet: hidden,
      );
      final seed = Fingerprint('01234567');
      await fixture.sql([
        "INSERT INTO view_members (view_id, member) VALUES ('other', 'secret:01234567')",
      ]);
      expect(ok(await first.isSoleView()), isFalse);
      expect(ok(await first.walletIds()), [wallet.id]);
      expect(ok(await first.holdsWallet(hidden.id)), isFalse);
      expect(ok(await first.holdsSeed(seed)), isFalse);
      expect(ok(await inventory.readRecoveryWallet(hidden.id)).id, hidden.id);

      authority.grant('other');
      final other = inventory.viewScope.capture();
      if (other == null) fail('Expected a replacement view');
      expect(ok(await other.holdsWallet(hidden.id)), isTrue);
      expect(ok(await other.holdsWallet(wallet.id)), isFalse);
      expect(ok(await other.holdsSeed(seed)), isTrue);
      expect(await first.holdsWallet(wallet.id), isA<Err>());
      await fixture.sql([
        "INSERT INTO view_members (view_id, member) VALUES ('other', 'secret:malformed')",
      ]);
      expect(await other.holdsSeed(seed), isA<Err>());
      await fixture.sql(['DROP TABLE wallet_members']);
      expect(await other.holdsWallet(hidden.id), isA<Err>());
      expect(await other.walletIds(), isA<Err>());
      await inventory.lock();
      expect(other.isCurrent, isFalse);
      expect(inventory.viewScope.capture(), isNull);
      authority.grant('other');
      expect(other.isCurrent, isFalse);
    },
  );
}
