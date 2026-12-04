import 'dart:async';
import 'dart:convert';

import 'package:swaps/src/data/boltz_swap_repository.dart';
import 'package:swaps/src/domain/entities/restored_swap.dart';
import 'package:swaps/src/domain/entities/swap.dart';
import 'package:test/test.dart';

import 'package:drift/native.dart';
import 'package:primitives/primitives.dart';
import 'package:swaps/src/data/db/boltz_swaps_database.dart';
import 'package:swaps/src/data/db/drift_swap_row_store.dart';
import 'package:swaps/src/data/models/swap_model.dart';
import 'package:swaps/src/data/swap_storage.dart';
import 'package:swaps/src/data/swap_store_impl.dart';
import 'package:swaps/src/domain/entities/swap_failure.dart';
import 'package:swaps/src/domain/view_scoped_swap_store.dart';
import 'package:swaps/testing.dart';

import 'support/real_swap_backends.dart';

void main() {
  group('rescued swap data', () {
    const restored = '{"id":"swap","out_amount":1000,"keys":"restored"}';

    Map<String, dynamic> decode(String blob) =>
        jsonDecode(blob) as Map<String, dynamic>;

    test('a swap unknown to the device stores the restored copy with the '
        'confirmed amount', () {
      final blob = rescuedSwapBlob(
        stored: null,
        restored: restored,
        confirmedLockupSat: 950,
      );

      expect(decode(blob)['keys'], 'restored');
      expect(decode(blob)['expected_onchain_amount'], 950);
    });

    test('the amount approved at creation survives the restored copy', () {
      const stored =
          '{"id":"swap","keys":"local","expected_onchain_amount":99000}';

      final blob = rescuedSwapBlob(
        stored: stored,
        restored: restored,
        confirmedLockupSat: 1000,
      );

      expect(decode(blob)['keys'], 'restored');
      expect(decode(blob)['expected_onchain_amount'], 99000);
    });

    test('stored data with no amount takes the confirmed one', () {
      final blob = rescuedSwapBlob(
        stored: '{"id":"swap","keys":"local"}',
        restored: restored,
        confirmedLockupSat: 950,
      );

      expect(decode(blob)['keys'], 'restored');
      expect(decode(blob)['expected_onchain_amount'], 950);
    });

    test('stored data that cannot be read is replaced', () {
      final blob = rescuedSwapBlob(
        stored: 'not json',
        restored: restored,
        confirmedLockupSat: 950,
      );

      expect(decode(blob)['keys'], 'restored');
      expect(decode(blob)['expected_onchain_amount'], 950);
    });

    test('without any amount the restored copy is stored as it is', () {
      expect(
        rescuedSwapBlob(
          stored: '{"id":"swap","keys":"local"}',
          restored: restored,
          confirmedLockupSat: null,
        ),
        restored,
      );
    });
  });

  test(
    'a legacy swap projects the rescued amount into received sats and fees',
    () async {
      const network = LiquidNetwork.mainnet;
      const id = 'legacyrescue';
      final database = BoltzSwapsDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final rows = DriftSwapRowStore(database);
      final storage = SwapStorage(
        rows: rows,
        secrets: ReproKeychainBackend().capability,
      );
      final engineStore = SwapStoreImpl(
        storage: storage,
        environment: NetworkEnv.mainnet,
      );
      final store = ViewScopedSwapStore(
        engineStore,
        engineStore,
        FakeSwapsViewScope(),
      );
      final row = SwapModel.chain(
        id: id,
        type: SwapType.liquidToBitcoin.name,
        status: SwapStatus.claimable.name,
        network: network.persistenceCode,
        keyIndex: 4,
        creationTime: DateTime.utc(2026).millisecondsSinceEpoch,
        sendWalletId: 'liquid',
        receiveWalletId: 'bitcoin',
        paymentAddress: 'lockup-address',
        paymentAmount: 100000,
        sendTxid: 'lockup-txid',
        boltzFees: 100,
        lockupFees: 300,
        claimFees: 500,
        serverNetworkFees: 200,
      ) as ChainSwapModel;
      await rows.store(row);

      final updates = StreamIterator(store.watch(id));
      addTearDown(updates.cancel);
      expect(await updates.moveNext(), isTrue);
      final initial = (updates.current as Ok<Swap, SwapsFailure>).value;
      expect(initial.expectedOnchainAmountSat, isNull);

      // A same-id swap on the other chain cannot supply this swap's amount.
      await rows.rememberRescuedClaimAmount(BitcoinNetwork.mainnet, id, 99000);
      expect((await store.get(id) as Ok<Swap, SwapsFailure>).value, initial);
      await storage.rememberRescuedClaimAmount(network, id, 98000);

      final fromTransaction =
          (await store.byTxId('lockup-txid') as Ok<Swap?, SwapsFailure>).value;
      expect(fromTransaction?.expectedOnchainAmountSat, 98000);
      expect(fromTransaction?.receieveAmount, 97500);
      expect(fromTransaction?.totalFeesSat, 2800);
      expect(
        await updates.moveNext().timeout(const Duration(seconds: 5)),
        isTrue,
      );
      expect(
        (updates.current as Ok<Swap, SwapsFailure>).value,
        fromTransaction,
      );
      expect(
        (await rows.fetch(network, id) as ChainSwapModel).expectedOnchainAmount,
        isNull,
      );

      await rows.store(row.copyWith(expectedOnchainAmount: 99000));
      final withRowAmount =
          (await store.get(id) as Ok<Swap, SwapsFailure>).value;
      expect(withRowAmount.expectedOnchainAmountSat, 99000);
      expect(withRowAmount.receieveAmount, 98500);
      expect(withRowAmount.totalFeesSat, 1800);
    },
  );

  group('expected lockup of a rescue', () {
    RestoredSwap restored({
      RestoredSwapKind kind = RestoredSwapKind.crossChain,
      SwapStatus status = SwapStatus.claimable,
      int amountSat = 1000,
    }) => RestoredSwap(
      id: 'swap',
      kind: kind,
      status: status,
      recoverable: true,
      amountSat: amountSat,
      createdAt: DateTime.utc(2026),
      fromAsset: 'L-BTC',
      toAsset: 'BTC',
    );

    test('the amount seen on chain is used when there is one', () {
      expect(restored().expectedLockupSat(seenOnChainSat: 950), 950);
    });

    test('with nothing seen on chain the provider amount is used', () {
      expect(restored().expectedLockupSat(seenOnChainSat: null), 1000);
    });

    test('an unknown provider amount leaves nothing to claim against', () {
      expect(
        restored(amountSat: 0).expectedLockupSat(seenOnChainSat: null),
        isNull,
      );
    });

    test('a refund or a submarine swap needs no amount', () {
      expect(
        restored(status: SwapStatus.failed)
            .expectedLockupSat(seenOnChainSat: 950),
        isNull,
      );
      expect(
        restored(kind: RestoredSwapKind.lightningSend)
            .expectedLockupSat(seenOnChainSat: 950),
        isNull,
      );
    });
  });

  group('amount check of a rescue', () {
    RescueAmountCheck chain(RescueLockupAmounts lockup, {int statedSat = 0}) =>
        lockup.check(statedSat: statedSat, isChainSwap: true);
    RescueAmountCheck receive(
      RescueLockupAmounts lockup, {
      int statedSat = 0,
    }) => lockup.check(statedSat: statedSat, isChainSwap: false);

    test('a chain swap is judged against our own lockup', () {
      const honest = RescueLockupAmounts(
        providerLockupSat: 99000,
        ownLockupSat: 100000,
      );
      const dust = RescueLockupAmounts(
        providerLockupSat: 1000,
        ownLockupSat: 100000,
      );

      expect(chain(honest, statedSat: 1000), RescueAmountCheck.ok);
      expect(chain(dust, statedSat: 1000), RescueAmountCheck.short);
    });

    test('five percent below our own lockup is still accepted', () {
      const atLimit = RescueLockupAmounts(
        providerLockupSat: 95000,
        ownLockupSat: 100000,
      );
      const below = RescueLockupAmounts(
        providerLockupSat: 94999,
        ownLockupSat: 100000,
      );

      expect(chain(atLimit), RescueAmountCheck.ok);
      expect(chain(below), RescueAmountCheck.short);
    });

    test('with no provider lockup visible the reported amount is judged '
        'against our own lockup', () {
      const ownOnly = RescueLockupAmounts(ownLockupSat: 1000000);

      expect(chain(ownOnly, statedSat: 1000), RescueAmountCheck.short);
      expect(chain(ownOnly, statedSat: 995000), RescueAmountCheck.ok);
    });

    test('a chain swap whose own lockup is unreadable cannot be judged', () {
      const providerOnly = RescueLockupAmounts(providerLockupSat: 1000);

      expect(
        chain(providerOnly, statedSat: 1000),
        RescueAmountCheck.unverified,
      );
      expect(
        chain(const RescueLockupAmounts(), statedSat: 1000),
        RescueAmountCheck.unverified,
      );
    });

    test('a Lightning receive is judged against the reported amount', () {
      const lockup = RescueLockupAmounts(providerLockupSat: 900);

      expect(receive(lockup, statedSat: 1000), RescueAmountCheck.short);
      expect(receive(lockup, statedSat: 900), RescueAmountCheck.ok);
      expect(
        receive(const RescueLockupAmounts(), statedSat: 1000),
        RescueAmountCheck.ok,
      );
    });

    test('with no amount at all there is nothing to judge', () {
      expect(chain(const RescueLockupAmounts()), RescueAmountCheck.ok);
    });
  });
}
