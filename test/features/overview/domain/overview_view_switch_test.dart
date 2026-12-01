import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:overview/catalogue.dart';
import 'package:overview/setup.dart' show CatalogueHomeSource;
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId, multiViewSupported;
import 'package:secrets/testing.dart';
import 'package:startup/startup.dart';
import 'package:sync/sync.dart';

import '../../../support/inventory_fixture.dart';

/// Home reads the wallets of the view in use: switching view replaces them
/// without any other trigger. Needs a build compiled with
/// `--dart-define=BULL_MULTI_VIEW=true` (`make secrets-multiview-test`).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'switching view replaces the home wallets with the new view\'s',
    () async {
      FakeSecureStoragePlatform().install();
      final directory = await Directory.systemTemp.createTemp(
        'overview-switch-',
      );
      final fixture = await InventoryFixture.open(directory);
      final inventory = fixture.inventory;
      final startup = ForegroundBalanceStartup.testing(
        catalogue: inventory.walletCatalogue,
        session: inventory.foregroundSession,
        transitions: const Stream<bool>.empty(),
        environmentChanging: () => false,
        readEnvironment: () async => NetworkEnv.mainnet,
        select: (_) async => const Ok([]),
        revisions: () => const Stream<WalletRevisionState>.empty(),
        capture: (_, _, {catalogue}) => null,
        demand: (_) async => const Err(SyncStorageFailure()),
      );
      final catalogue = OverviewCatalogue.mount(
        balances: startup.observation,
        inventory: inventory,
      );
      final home = CatalogueHomeSource(catalogue);
      addTearDown(() async {
        await catalogue.close();
        await startup.dispose();
        await fixture.close();
        await directory.delete(recursive: true);
      });

      final views = inventory.openedViews ?? fail('Expected an open inventory');
      const first = ViewId('all');
      final other = switch (await views.administration.create(name: 'Other')) {
        Ok(:final value) => value.id,
        Err(:final failure) => fail(
          'Creating the second view failed: $failure',
        ),
      };
      const id = 'wpkh([01234567/84h/0h/0h])';
      await fixture.addPublicWallet(id: id, network: 'bitcoinMainnet');

      List<String> wallets() => [
        for (final wallet in home.snapshot.wallets) wallet.entry.key.id,
      ];
      Future<void> until(List<String> expected) async {
        if (home.snapshot.status == OverviewCatalogueStatus.ready ||
            home.snapshot.status == OverviewCatalogueStatus.empty) {
          if (wallets().join() == expected.join()) return;
        }
        await home.changes
            .firstWhere(
              (_) =>
                  (home.snapshot.status == OverviewCatalogueStatus.ready ||
                      home.snapshot.status == OverviewCatalogueStatus.empty) &&
                  wallets().join() == expected.join(),
            )
            .timeout(const Duration(seconds: 5));
      }

      startup.admitUnlock();
      startup.initialized(const Err(SyncStorageFailure()));
      await until([id]);

      expect(await views.activate(other), isA<Ok>());
      await until([]);
      expect(home.snapshot.status, OverviewCatalogueStatus.empty);

      expect(await views.activate(first), isA<Ok>());
      await until([id]);
      expect(home.snapshot.status, OverviewCatalogueStatus.ready);
    },
    skip: multiViewSupported ? false : 'Requires BULL_MULTI_VIEW=true',
  );
}
