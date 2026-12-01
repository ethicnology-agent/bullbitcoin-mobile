import 'package:bull_exchange/setup.dart';
import 'package:exchange/exchange.dart';
import 'package:exchange/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:preferences/preferences.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dart:io';

class _Preferences extends Mock implements Preferences {}

final class _StoresOn implements InstallationWideStores {
  const _StoresOn();

  @override
  Future<bool> off() async => false;

  @override
  Stream<bool> get changes => const Stream.empty();
}

void main() {
  late _Preferences preferences;

  setUp(() {
    preferences = _Preferences();
  });

  Future<ExchangeAvailability> tradingEntry(ExchangePlatform platform) async {
    final exchange = BullExchangeServices.open(
      storage: InMemoryExchangeCredentialStorage(),
      preferences: preferences,
      installation: const _StoresOn(),
      platform: platform,
    );
    addTearDown(exchange.close);
    final result = await exchange.guardTradingEntry();
    return (result as Ok<ExchangeAvailability, ExchangeFailure>).value;
  }

  test(
    'unreadable iOS preferences send trading to the website without failing',
    () async {
      when(preferences.fetch)
          .thenAnswer((_) async => const Err(PreferencesReadFailure()));

      expect(
        await tradingEntry(ExchangePlatform.ios),
        ExchangeAvailability.websiteOnly,
      );
    },
  );

  test('the non-iOS platform check does not read preferences', () async {
    expect(
      await tradingEntry(ExchangePlatform.other),
      isNot(ExchangeAvailability.websiteOnly),
    );
    verifyZeroInteractions(preferences);
  });

  test('the iOS superuser override keeps trading reachable', () async {
    when(preferences.fetch).thenAnswer(
      (_) async => const Ok(
        SettingsEntity(
          environment: Environment.mainnet,
          bitcoinUnit: BitcoinUnit.btc,
          currencyCode: 'CAD',
          isSuperuser: true,
        ),
      ),
    );

    expect(
      await tradingEntry(ExchangePlatform.ios),
      isNot(ExchangeAvailability.websiteOnly),
    );
  });

  group('a protected installation (R3)', () {
    late Directory directory;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      when(preferences.fetch)
          .thenAnswer((_) async => const Err(PreferencesReadFailure()));
      directory = await Directory.systemTemp.createTemp('exchange-r3-');
    });

    tearDown(() => directory.delete(recursive: true));

    Future<Exchange> exchangeFor({required bool protected}) async {
      final opened = await openInventoryForTesting(
        directory,
        protected: protected,
      );
      addTearDown(opened.close);
      final exchange = BullExchangeServices.open(
        storage: InMemoryExchangeCredentialStorage(),
        preferences: preferences,
        installation: opened.inventory.installationWideStores,
        platform: ExchangePlatform.other,
      );
      addTearDown(exchange.close);
      return exchange;
    }

    Matcher refused() => isA<Err<Object?, ExchangeFailure>>().having(
      (err) => err.failure,
      'failure',
      isA<ExchangeInstallationOffFailure>(),
    );

    test('a PIN hides and refuses the Exchange only in a build with multiple '
        'views', () async {
      final exchange = await exchangeFor(protected: true);

      expect(await exchange.installationOff(), multiViewSupported);
      final entry = await exchange.guardTradingEntry();
      final operations = [
        await exchange.resolveAccess(),
        await exchange.enableAccess(),
        await exchange.applyInitialChoice(true),
        await exchange.hasPendingOrders(),
      ];
      if (multiViewSupported) {
        expect(
          (entry as Ok<ExchangeAvailability, ExchangeFailure>).value,
          ExchangeAvailability.hidden,
        );
        expect(operations, everyElement(refused()));
        expect(await exchange.networkUnavailable(), isTrue);
        verifyZeroInteractions(preferences);
      } else {
        expect(operations, everyElement(isNot(refused())));
      }
    });

    test('without a PIN the Exchange is not refused in any build', () async {
      final exchange = await exchangeFor(protected: false);

      expect(await exchange.installationOff(), isFalse);
      expect(await exchange.hasPendingOrders(), isNot(refused()));
    });
  });
}
