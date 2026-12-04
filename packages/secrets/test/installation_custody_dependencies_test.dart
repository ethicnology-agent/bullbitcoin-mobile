import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/custody.dart';

final class _Unavailable extends Failure {
  const _Unavailable();
}

void main() {
  final seed = Fingerprint('01234567');
  late Set<String> wallets;
  late Result<bool, Failure> exchange;
  late bool arkUnprovisioned;
  late bool arkAvailable;
  late CustodyHold silent;
  late Result<bool, Failure>? payjoin;
  late Map<String, Result<bool, Failure>> funding;
  late InstallationCustodyDependencies dependencies;

  setUp(() {
    wallets = {'first', 'second'};
    exchange = const Ok(false);
    arkUnprovisioned = false;
    arkAvailable = true;
    silent = CustodyHold.none;
    payjoin = const Ok(false);
    funding = {};
    dependencies = InstallationCustodyDependencies(
      walletsForSeed: (_) async => Ok(wallets),
      networksForSeed: (_) async => const Ok({NetworkEnv.mainnet}),
      silent: (_) async => silent,
      swaps: (_) async => CustodyHold.none,
      payjoin: (_) {
        final result = payjoin;
        return result == null ? null : Future.value(result);
      },
      arkFunding: () =>
          arkAvailable ? (id) async => funding[id] ?? const Ok(false) : null,
      arkRemainsUnprovisioned: () async => arkUnprovisioned,
      exchange: (_) async => exchange,
    );
  });

  test('unverified exchange orders retain a wallet and a seed', () async {
    exchange = const Err(_Unavailable());
    expect(
      await dependencies.wallet('first', NetworkEnv.mainnet),
      CustodyHold.unknown,
    );
    expect(await dependencies.seed(seed), CustodyHold.unknown);
    wallets = {};
    expect(await dependencies.seed(seed), CustodyHold.unknown);
    exchange = const Ok(true);
    expect(await dependencies.seed(seed), CustodyHold.held);
    exchange = const Ok(false);
    expect(await dependencies.seed(seed), CustodyHold.none);
  });

  test('an unavailable Ark store requires proof of no provisioning', () async {
    arkAvailable = false;
    expect(
      await dependencies.wallet('first', NetworkEnv.mainnet),
      CustodyHold.unknown,
    );
    arkUnprovisioned = true;
    expect(
      await dependencies.wallet('first', NetworkEnv.mainnet),
      CustodyHold.none,
    );
  });

  test('checks Ark funding for all recovery wallets of a seed', () async {
    funding['second'] = const Ok(true);
    expect(
      await dependencies.wallet('first', NetworkEnv.mainnet),
      CustodyHold.none,
    );
    expect(await dependencies.seed(seed), CustodyHold.held);
    funding['second'] = const Err(_Unavailable());
    expect(await dependencies.seed(seed), CustodyHold.unknown);
  });

  test(
    'a missing Payjoin inventory and a Silent Payments hold retain custody',
    () async {
      payjoin = null;
      expect(
        await dependencies.wallet('first', NetworkEnv.mainnet),
        CustodyHold.unknown,
      );
      silent = CustodyHold.held;
      expect(await dependencies.seed(seed), CustodyHold.held);
    },
  );
}
