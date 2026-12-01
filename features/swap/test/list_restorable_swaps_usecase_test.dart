import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';
import 'package:swap_feature/src/domain/usecases/list_restorable_swaps_usecase.dart';
import 'package:swaps/swaps.dart';

class _Restore extends Mock implements RestoreSwapsUsecase {}

const _openedId = 'wpkh([01234567/84h/1h/0h])';

RestoredSwap _restored(String id, {bool recoverable = true}) => RestoredSwap(
  id: id,
  kind: RestoredSwapKind.crossChain,
  status: SwapStatus.failed,
  recoverable: recoverable,
  amountSat: 1000,
  createdAt: DateTime.utc(2026),
  fromAsset: 'BTC',
  toAsset: 'L-BTC',
);

Swap _stored(String id, {required String send, required String receive}) =>
    Swap.chain(
      id: id,
      keyIndex: 0,
      type: SwapType.bitcoinToLiquid,
      status: SwapStatus.failed,
      environment: SwapEnvironment.mainnet,
      creationTime: DateTime.utc(2026),
      sendWalletId: send,
      paymentAddress: 'bc1qexample',
      paymentAmount: 1000,
      sendTxid: 'lockup-$id',
      receiveWalletId: receive,
    );

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('restore-r3-');
  });

  tearDown(() => directory.delete(recursive: true));

  test('restore lists every swap, but hides a stored swap of wallets the '
      'session cannot read and unstored resolved history, only in a build '
      'with multiple views (R3)', () async {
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
    final restore = _Restore();
    when(restore.execute).thenAnswer(
      (_) async => Ok([
        RestorableSwap(
          swap: _restored('mine'),
          existsLocally: true,
          locallyUnresolved: true,
          stored: _stored('mine', send: _openedId, receive: 'hidden-l'),
        ),
        RestorableSwap(
          swap: _restored('theirs'),
          existsLocally: true,
          locallyUnresolved: true,
          stored: _stored('theirs', send: 'hidden-b', receive: 'hidden-l'),
        ),
        RestorableSwap(swap: _restored('lost'), existsLocally: false),
        RestorableSwap(
          swap: _restored('history', recoverable: false),
          existsLocally: false,
        ),
      ]),
    );

    final listed = await ListRestorableSwapsUsecase(
      restore,
      inventory,
      inventory.installationWideStores,
    ).execute();

    expect(
      (listed as Ok<List<RestorableSwap>, SwapsFailure>).value.map(
        (restorable) => restorable.swap.id,
      ),
      multiViewSupported
          ? ['mine', 'lost']
          : ['mine', 'theirs', 'lost', 'history'],
      reason: 'restore itself is never refused, so no swap is stranded',
    );
  });
}
