import 'package:primitives/primitives.dart' show LiquidNetwork;
import 'package:swaps/swaps.dart' show AutoSwap, BoltzSwapsDatabase;
import 'package:swaps/src/data/auto_swap_settings_repository_impl.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BoltzSwapsDatabase database;
  late AutoSwapSettingsRepositoryImpl repository;

  setUp(() {
    database = BoltzSwapsDatabase(NativeDatabase.memory());
    repository = AutoSwapSettingsRepositoryImpl(database);
  });

  tearDown(() => database.close());

  test('a persisted row that breaks a rule still loads', () async {
    const legacy = AutoSwap(
      balanceThresholdSats: 10000,
      triggerBalanceSats: 15000,
      feeThresholdPercent: 50,
    );
    await repository.updateAutoSwapParams(
      LiquidNetwork.mainnet,
      legacy,
      view: 'all',
    );
    final loaded = await repository.getAutoSwapParams(
      LiquidNetwork.mainnet,
      view: 'all',
    );
    expect(loaded, legacy);
    expect(loaded.violation, isNotNull);
  });

  test('each Liquid network keeps its own settings', () async {
    const mainnet = AutoSwap(enabled: false, balanceThresholdSats: 111111);
    const testnet = AutoSwap(enabled: false, balanceThresholdSats: 222222);
    const regtest = AutoSwap(enabled: false, balanceThresholdSats: 333333);

    await repository.updateAutoSwapParams(
      LiquidNetwork.mainnet,
      mainnet,
      view: 'all',
    );
    await repository.updateAutoSwapParams(
      LiquidNetwork.testnet,
      testnet,
      view: 'all',
    );
    await repository.updateAutoSwapParams(
      LiquidNetwork.regtest,
      regtest,
      view: 'all',
    );

    expect(
      await repository.getAutoSwapParams(LiquidNetwork.mainnet, view: 'all'),
      mainnet,
    );
    expect(
      await repository.getAutoSwapParams(LiquidNetwork.testnet, view: 'all'),
      testnet,
    );
    expect(
      await repository.getAutoSwapParams(LiquidNetwork.regtest, view: 'all'),
      regtest,
    );
  });

  test('an untouched network reads the disabled defaults', () async {
    const saved = AutoSwap(enabled: false, balanceThresholdSats: 111111);
    await repository.updateAutoSwapParams(
      LiquidNetwork.mainnet,
      saved,
      view: 'all',
    );

    // Regtest starts from the same thresholds, disabled, and never inherits
    // mainnet's consent, recipient or blocking flags.
    final regtest = await repository.getAutoSwapParams(
      LiquidNetwork.regtest,
      view: 'all',
    );
    expect(regtest, const AutoSwap(enabled: false));
    expect(regtest.enabled, isFalse);
    expect(regtest.balanceThresholdSats, const AutoSwap().balanceThresholdSats);
    expect(regtest.balanceThresholdSats, isNot(saved.balanceThresholdSats));
    expect(regtest.recipientWalletId, isNull);
    expect(
      await repository.getAutoSwapParams(LiquidNetwork.mainnet, view: 'all'),
      saved,
    );
  });

  test(
    'each view keeps its own settings and never overwrites another',
    () async {
      const visible = AutoSwap(
        enabled: false,
        balanceThresholdSats: 111111,
        recipientWalletId: 'visible-btc',
      );
      const hidden = AutoSwap(
        enabled: false,
        balanceThresholdSats: 222222,
        recipientWalletId: 'hidden-btc',
      );
      await repository.updateAutoSwapParams(
        LiquidNetwork.mainnet,
        visible,
        view: 'visible',
      );
      await repository.updateAutoSwapParams(
        LiquidNetwork.mainnet,
        hidden,
        view: 'hidden',
      );
      await repository.updateAutoSwapParams(
        LiquidNetwork.mainnet,
        visible.copyWith(balanceThresholdSats: 333333),
        view: 'visible',
      );

      expect(
        await repository.getAutoSwapParams(
          LiquidNetwork.mainnet,
          view: 'hidden',
        ),
        hidden,
      );
      expect(
        (await repository.getAutoSwapParams(
          LiquidNetwork.mainnet,
          view: 'visible',
        )).balanceThresholdSats,
        333333,
      );
      // A view that never saved reads the defaults, not another view's row.
      expect(
        await repository.getAutoSwapParams(LiquidNetwork.mainnet, view: 'new'),
        freshInstallAutoSwap,
      );
    },
  );

  test('writing one network never overwrites another', () async {
    const mainnet = AutoSwap(enabled: false, balanceThresholdSats: 111111);
    const regtest = AutoSwap(enabled: false, balanceThresholdSats: 333333);
    await repository.updateAutoSwapParams(
      LiquidNetwork.mainnet,
      mainnet,
      view: 'all',
    );
    await repository.updateAutoSwapParams(
      LiquidNetwork.regtest,
      regtest,
      view: 'all',
    );

    expect(
      await repository.getAutoSwapParams(LiquidNetwork.mainnet, view: 'all'),
      mainnet,
    );
    expect(
      await repository.getAutoSwapParams(LiquidNetwork.testnet, view: 'all'),
      freshInstallAutoSwap,
    );
  });

  test('a new view reads exactly what a fresh installation seeds', () async {
    await seedFreshInstallAutoSwap(database);

    for (final network in LiquidNetwork.values) {
      expect(
        await repository.getAutoSwapParams(network, view: 'new'),
        await repository.getAutoSwapParams(network, view: 'all'),
        reason: network.name,
      );
    }
    // Same enabled state and warning as the seeded rows.
    final mainnet = await repository.getAutoSwapParams(
      LiquidNetwork.mainnet,
      view: 'new',
    );
    expect(mainnet.enabled, isTrue);
    expect(mainnet.showWarning, isTrue);
  });
}
