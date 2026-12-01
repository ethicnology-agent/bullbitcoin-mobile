import 'dart:async';

import 'package:exchange/exchange.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show InstallationWideStores;

final class _Stores implements InstallationWideStores {
  bool value;
  final controller = StreamController<bool>.broadcast();

  _Stores(this.value);

  @override
  Future<bool> off() async => value;

  @override
  Stream<bool> get changes => controller.stream;
}

void main() {
  for (final off in [false, true]) {
    test(
      'the notification socket ${off ? 'never reads' : 'reads'} its key '
      'while the installation-wide stores are ${off ? 'off' : 'on'} (R3)',
      () async {
        var reads = 0;
        final stores = _Stores(off);
        addTearDown(stores.controller.close);
        final exchange = Exchange.open(
          installation: stores,
          mainnetEndpoint: Uri.parse('https://mainnet.example.invalid'),
          testnetEndpoint: Uri.parse('https://testnet.example.invalid'),
          readSession: () async => const Err(ExchangeNotAuthenticatedFailure()),
          notifications: (
            readKey: ({required isTestnet}) async {
              reads++;
              return const Ok<String?, Failure>(null);
            },
          ),
        );
        addTearDown(exchange.close);

        final _ = await exchange.connectNotifications(
          ExchangeEnvironment.mainnet,
        );
        await pumpEventQueue();

        expect(reads, off ? 0 : greaterThan(0));
      },
    );
  }

  test('turning the stores off closes a live socket without failing', () async {
    final stores = _Stores(false);
    addTearDown(stores.controller.close);
    final exchange = Exchange.open(
      installation: stores,
      mainnetEndpoint: Uri.parse('https://mainnet.example.invalid'),
      testnetEndpoint: Uri.parse('https://testnet.example.invalid'),
      readSession: () async => const Err(ExchangeNotAuthenticatedFailure()),
    );
    addTearDown(exchange.close);

    stores.value = true;
    stores.controller.add(true);
    await pumpEventQueue();

    expect(stores.controller.hasListener, isTrue);
    await exchange.close();
    expect(stores.controller.hasListener, isFalse);
  });
}
