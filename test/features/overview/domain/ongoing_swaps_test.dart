import 'package:swaps/swaps.dart';
import 'package:primitives/primitives.dart';
import 'package:overview/overview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:secrets/secrets.dart' show WalletInventory;
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';

import 'dart:io';

class _MockSwapStore extends Mock implements SwapStore {}

class _MockInventory extends Mock implements WalletInventory {}

final class _StoresOn implements InstallationWideStores {
  const _StoresOn();

  @override
  Future<bool> off() async => false;

  @override
  Stream<bool> get changes => const Stream.empty();
}

List<Swap> _valueOf(Result<List<Swap>, OngoingSwapsFailure> result) =>
    switch (result) {
      Ok(:final value) => value,
      Err(:final failure) => fail('expected an Ok, got ${failure.runtimeType}'),
    };

Swap _chain(
  String id, {
  SwapStatus status = SwapStatus.paid,
  String? sendTxid = 'lockup',
  DateTime? created,
}) => Swap.chain(
  id: id,
  keyIndex: 0,
  type: SwapType.bitcoinToLiquid,
  status: status,
  environment: SwapEnvironment.mainnet,
  creationTime: created ?? DateTime.utc(2026),
  sendWalletId: 'w1',
  paymentAddress: 'bc1qexampleaddress',
  paymentAmount: 1000,
  sendTxid: sendTxid,
  receiveWalletId: 'w2',
);

Swap _unpaidInvoice() => Swap.lnReceive(
  id: 'invoice',
  keyIndex: 1,
  type: SwapType.lightningToLiquid,
  status: SwapStatus.pending,
  environment: SwapEnvironment.mainnet,
  creationTime: DateTime.utc(2026, 2),
  receiveWalletId: 'w2',
  invoice: '',
);

/// A wallet id the inventory can read back.
const _openedId = 'wpkh([01234567/84h/1h/0h])';

void main() {
  late _MockSwapStore swapStore;
  late OngoingSwaps reader;

  setUp(() {
    swapStore = _MockSwapStore();
    reader = OngoingSwaps(
      swapStore,
      inventory: _MockInventory(),
      installation: const _StoresOn(),
    );
  });

  test('lists the swaps in progress, newest first', () async {
    when(() => swapStore.ongoing()).thenAnswer(
      (_) async => Ok([
        _chain('older', created: DateTime.utc(2026, 1)),
        _chain('newer', created: DateTime.utc(2026, 3)),
      ]),
    );

    final swaps = _valueOf(await reader.read());

    expect(swaps.map((swap) => swap.id), ['newer', 'older']);
  });

  test('leaves out swaps nothing has moved for', () async {
    when(() => swapStore.ongoing()).thenAnswer(
      (_) async => Ok([
        _chain('dead', status: SwapStatus.pending, sendTxid: null),
        _unpaidInvoice(),
        _chain('sent', status: SwapStatus.pending),
      ]),
    );

    final swaps = _valueOf(await reader.read());

    expect(swaps.map((swap) => swap.id), ['sent']);
  });

  test('no swaps is an empty list, not a failure', () async {
    when(() => swapStore.ongoing()).thenAnswer((_) async => const Ok([]));

    expect(_valueOf(await reader.read()), isEmpty);
  });

  test('sanitizes a failed swap read', () async {
    when(() => swapStore.ongoing()).thenAnswer(
      (_) async => const Err(
        SwapsUnexpectedFailure(
          'boltz api 502 at https://api.boltz.exchange/v2',
        ),
      ),
    );

    final failure = switch (await reader.read()) {
      Ok() => fail('expected an Err, got Ok'),
      Err(:final failure) => failure,
    };
    expect(failure, isA<OngoingSwapsUnavailableFailure>());
    expect(failure.logMessage, isNot(contains('api.boltz.exchange')));
  });

  group('a protected installation (R3)', () {
    late Directory directory;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('ongoing-swaps-r3-');
      when(() => swapStore.ongoing()).thenAnswer(
        (_) async => Ok([
          Swap.chain(
            id: 'mine',
            keyIndex: 3,
            type: SwapType.liquidToBitcoin,
            status: SwapStatus.paid,
            environment: SwapEnvironment.mainnet,
            creationTime: DateTime.utc(2026, 3),
            sendWalletId: 'hidden-liquid',
            paymentAddress: 'lq1qexampleaddress',
            paymentAmount: 1000,
            sendTxid: 'lockup',
            receiveWalletId: _openedId,
          ),
          Swap.chain(
            id: 'theirs',
            keyIndex: 2,
            type: SwapType.bitcoinToLiquid,
            status: SwapStatus.paid,
            environment: SwapEnvironment.mainnet,
            creationTime: DateTime.utc(2026, 2),
            sendWalletId: 'hidden-send',
            paymentAddress: 'bc1qexampleaddress',
            paymentAmount: 1000,
            sendTxid: 'lockup',
            receiveWalletId: 'hidden-receive',
          ),
        ]),
      );
    });

    tearDown(() => directory.delete(recursive: true));

    test('Home lists only the swaps of wallets the session reads, only in a '
        'build with multiple views', () async {
      final opened = await openInventoryForTesting(directory);
      addTearDown(opened.close);
      final inventory = opened.inventory;
      expect(
        await inventory.registerWallet(
          RegisteredWallet(
            id: _openedId,
            secretFingerprint: null,
            masterFingerprint: '01234567',
            signer: 'remote',
            network: 'bitcoinTestnet',
            xpub: 'tpubMarker',
            externalDescriptor: "wpkh([01234567/84'/1'/0']tpubMarker/0/*)",
            internalDescriptor: "wpkh([01234567/84'/1'/0']tpubMarker/1/*)",
            label: null,
            birthday: null,
            isDefault: false,
          ),
        ),
        isA<Ok<void, Failure>>(),
      );
      expect(await inventory.setCredential('1234'), isA<Ok<void, Failure>>());

      final swaps = _valueOf(
        await OngoingSwaps(
          swapStore,
          inventory: inventory,
          installation: inventory.installationWideStores,
        ).read(),
      );

      expect(
        swaps.map((swap) => swap.id),
        multiViewSupported ? ['mine'] : ['mine', 'theirs'],
        reason:
            'the swap into the opened wallet w2 stays listed in every '
            'build; a release build keeps every swap',
      );
    });
  });
}
