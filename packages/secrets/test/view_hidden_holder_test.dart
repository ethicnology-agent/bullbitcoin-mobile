import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

void main() => multiViewSuite(_suite);

/// Two installations that look the same from the view in use give the same
/// outcome, whether or not a view the session cannot open holds something.
void _suite() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const seed = 'abcdef01';
  final hiddenLocal = viewWallet('hidden', signer: 'local', fingerprint: seed);
  final watch = viewWallet('watch');

  /// An installation whose view in use is `work`, protected, holding [seed]
  /// without any wallet of it. With [hidden], the view `all`, which this
  /// session never opens, also holds a local wallet of [seed] and [watch].
  Future<
    ({
      ViewFixture fixture,
      SecretsInventory inventory,
      ViewProofs proofs,
      SessionAuthority authority,
    })
  >
  installation({required bool hidden}) async {
    final fixture = await ViewFixture.create();
    final proofs = ViewProofs();
    final authority = SessionAuthority();
    final inventory = ok(
      await SecretsInventory.open(
        file: fixture.file,
        admission: fixture.admission,
        backupVerification: proofs,
        authority: authority,
      ),
    );
    if (hidden) {
      await inventory.insertWalletInViewForTesting(
        view: 'all',
        wallet: hiddenLocal,
      );
      await inventory.insertWalletInViewForTesting(view: 'all', wallet: watch);
    }
    await fixture.sqlWhileOpen(inventory, [
      "INSERT OR IGNORE INTO views (id, name, background_enabled) "
          "VALUES ('work', 'Work', 1)",
      "INSERT INTO view_members (view_id, member) "
          "VALUES ('work', 'secret:$seed')",
    ]);
    await fixture.protect('work', '582039');
    authority.grant('work');
    return (
      fixture: fixture,
      inventory: inventory,
      proofs: proofs,
      authority: authority,
    );
  }

  Future<Failure?> outcome(
    Future<Result<void, SecretFailure>> Function(SecretsInventory) command, {
    required bool hidden,
    void Function(ViewProofs)? arrange,
  }) async {
    final installed = await installation(hidden: hidden);
    try {
      arrange?.call(installed.proofs);
      return switch (await command(installed.inventory)) {
        Ok() => null,
        Err(:final failure) => failure,
      };
    } finally {
      await installed.inventory.close();
      await installed.fixture.close();
    }
  }

  test('a wallet of a seed this view holds owes the same backup whether or '
      'not a hidden view holds a wallet of it', () async {
    final sibling = viewWallet(
      'sibling',
      signer: 'local',
      fingerprint: seed,
      network: 'bitcoinMainnet',
    );
    final results = [
      for (final hidden in [false, true])
        await outcome(
          (inventory) => inventory.registerWallet(sibling),
          hidden: hidden,
          arrange: (proofs) => proofs.missing.add(seed),
        ),
    ];
    expect(results[0], isA<BackupRequiredFailure>());
    expect(results[1], isA<BackupRequiredFailure>());
  });
}
