import 'dart:io';
import 'dart:typed_data';

import 'package:bull_payjoin/bull_payjoin.dart';
import 'package:bull_payjoin/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:mocktail/mocktail.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';

import 'support/inventory_fixture.dart';

class _Sessions extends Mock implements PayjoinSessions {}

class _UnusedPorts extends Fake
    implements
        PayjoinWalletPort,
        PayjoinBlockchainPort,
        PayjoinFeesPort,
        PayjoinTransactionPort,
        PayjoinLabelsPort,
        PayjoinCodecPort {}

class _LegacyData extends Mock implements PayjoinLegacyDataPort {}

class _Log extends Fake implements PayjoinLogPort {
  @override
  void write(PayjoinLogEvent event) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'wallet removal consults the Payjoin hold for the departing wallet',
    () async {
      FakeSecureStoragePlatform().install();
      final directory = await Directory.systemTemp.createTemp('payjoin-veto-');
      addTearDown(() => directory.delete(recursive: true));
      final services = GetIt.asNewInstance();
      final fixture = await InventoryFixture.compose(directory, services);
      addTearDown(() async {
        await services.reset();
        await fixture.close();
      });
      final inventory = fixture.inventory;
      expect(await inventory.authenticate(''), isA<Ok>());
      final session =
          inventory.foregroundSession.capture() ??
          fail('expected a live session');

      const walletId = 'held-wallet';
      await fixture.addPublicWallet(id: walletId, network: 'bitcoinMainnet');
      final sessions = _Sessions();
      services.registerSingleton<PayjoinSessions>(sessions);

      when(() => sessions.walletDeletionHold({walletId}))
          .thenAnswer((_) async => PayjoinWalletHold.held);
      expect(
        await inventory.deleteWallet(walletId, session: session),
        isA<Err<void, SecretFailure>>().having(
          (result) => result.failure,
          'failure',
          isA<SecretInUseFailure>(),
        ),
      );

      when(() => sessions.walletDeletionHold({walletId}))
          .thenAnswer((_) async => PayjoinWalletHold.unknown);
      expect(
        await inventory.deleteWallet(walletId, session: session),
        isA<Err<void, SecretFailure>>().having(
          (result) => result.failure,
          'failure',
          isA<StoreSecretFailure>(),
        ),
      );
      verify(() => sessions.walletDeletionHold({walletId})).called(2);
      verifyNoMoreInteractions(sessions);
      expect(
        await inventory.findWallet(walletId),
        isA<Ok<RegisteredWallet?, SecretFailure>>().having(
          (result) => result.value?.id,
          'wallet ID',
          walletId,
        ),
      );
    },
  );
  test(
    'an expired Payjoin receiver vetoes removal before and after restart',
    () async {
      FakeSecureStoragePlatform().install();
      final directory = await Directory.systemTemp.createTemp(
        'payjoin-restart-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final services = GetIt.asNewInstance();
      final fixture = await InventoryFixture.compose(directory, services);
      addTearDown(() async {
        await services.reset();
        await fixture.close();
      });
      final inventory = fixture.inventory;
      expect(await inventory.authenticate(''), isA<Ok>());
      final session =
          inventory.foregroundSession.capture() ??
          fail('expected a live session');
      const walletId = 'recovering-wallet';
      await fixture.addPublicWallet(id: walletId, network: 'bitcoinMainnet');

      final legacy = _LegacyData();
      when(legacy.readSnapshot).thenAnswer(
        (_) async => PayjoinLegacySnapshot(
          sourceSchemaVersion: 14,
          senders: const [],
          receivers: [
            PayjoinLegacyReceiver(
              id: 'expired-receiver',
              address: 'address',
              isTestnet: false,
              protocolState: '[]',
              walletId: walletId,
              payjoinUri: 'bitcoin:address',
              maximumFeeRateSatPerVbyte: BigInt.one,
              createdAt: 1,
              expireAfterSec: 3600,
              originalTransaction: Uint8List.fromList([1]),
              originalTransactionId: 'original',
              amountSat: 1000,
              proposalPsbt: null,
              transactionId: null,
              isExpired: true,
              isCompleted: false,
            ),
          ],
        ),
      );
      final ports = _UnusedPorts();
      final path = '${directory.path}/payjoin.sqlite';
      for (var launch = 0; launch < 2; launch++) {
        final lifecycle = switch (await openPayjoinForTesting(
          databasePath: path,
          wallet: ports,
          blockchain: ports,
          fees: ports,
          transactions: ports,
          labels: ports,
          legacyData: legacy,
          log: _Log(),
          codec: ports,
        )) {
          Ok(:final value) => value,
          Err(:final failure) => fail('${failure.runtimeType}'),
        };
        services.registerSingleton<PayjoinSessions>(lifecycle.payjoin.sessions);
        try {
          expect(
            await inventory.deleteWallet(walletId, session: session),
            isA<Err<void, SecretFailure>>().having(
              (result) => result.failure,
              'failure',
              isA<SecretInUseFailure>(),
            ),
          );
        } finally {
          await services.unregister<PayjoinSessions>();
          await lifecycle.dispose();
        }
      }
      verify(legacy.readSnapshot).called(1);
      expect(
        await inventory.findWallet(walletId),
        isA<Ok<RegisteredWallet?, SecretFailure>>().having(
          (result) => result.value?.id,
          'wallet ID',
          walletId,
        ),
      );
    },
  );
}
