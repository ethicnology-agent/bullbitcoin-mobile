import 'dart:io';

import 'package:bull_logger/bull_logger.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/custody.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';
import 'package:settings/src/wallet_details/domain/delete_wallet_usecase.dart';
import 'package:settings/src/wallet_details/domain/wallet_details_failure.dart';
import 'package:signers/signers.dart' show SignerDevice;
import 'package:swaps/order_swaps.dart';
import 'package:swaps/swaps.dart';

import '../support/fakes.dart';
import '../support/inventory.dart';

class _MockOrderSwaps extends Mock implements OrderSwaps {}

/// The backup proofs the deletion stage judges, per test. A seed is missing
/// unless this test states it is verified.
final class _Proofs implements InventoryBackupVerification {
  final Set<Fingerprint> verified = {};
  bool unreadable = false;

  @override
  Future<Result<BackupProof, SecretFailure>> verify(
    Fingerprint secret, {
    String? replacingWallet,
  }) async => unreadable
      ? const Err(BackupStateUnavailableFailure())
      : Ok(
          verified.contains(secret)
              ? BackupProof.verified
              : BackupProof.missing,
        );
}

/// Fail-closed wallet deletion, against the real inventory and the real
/// [Secrets] keystore.
///
/// The inventory owns the registrations and the custody references, so the
/// checks that matter — a remaining local wallet keeps its seed, a watch-only
/// origin does not, an unprovable read refuses — are asserted on the stores the
/// product uses rather than on mocks that would agree with the usecase.
///
/// Stage order, as asserted below: pending Exchange orders, inventory read,
/// default refusal, ongoing swaps, removal from the view, then the custody
/// coordinator's deferred deletions: native store, inventory removal, catalog
/// confirmation, then signer-device cleanup and orphan-seed cleanup. Any
/// failure before the confirmation leaves the association and the seed alone.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const words = [
    'abandon',
    'abandon',
    'abandon',
    'abandon',
    'abandon',
    'abandon',
    'abandon',
    'abandon',
    'abandon',
    'abandon',
    'abandon',
    'about',
  ];

  late Directory logDirectory;
  late FakeSecureStoragePlatform storage;
  late Secrets secrets;
  late String fingerprint;
  late String walletId;
  late String seedKey;
  late InventoryFixture inventory;
  late FakeNativeStores native;
  late FakeSwapStore swaps;
  late _MockOrderSwaps orders;
  late _Proofs proofs;
  late SeedReferences references;
  late DeleteWalletUsecase usecase;

  Iterable<String> storedSeeds() =>
      storage.entries.keys.where((key) => key.startsWith('seed_'));

  Future<List<String>> deletionLog() async {
    final messages = <String>[];
    for (final row in await log.readLogs()) {
      final columns = row.split('\t');
      if (columns.length < 3) continue;
      final message = columns[2];
      if (message.startsWith('Wallet delete') ||
          message.startsWith('Wallet deleted') ||
          message.startsWith('Seed ')) {
        messages.add(message);
      }
    }
    return messages;
  }

  Future<void> registerLocal(
    String id, {
    bool isDefault = false,
    String? secret,
  }) => inventory.register(
    walletRow(
      id: id,
      masterFingerprint: secret ?? fingerprint,
      secretFingerprint: secret ?? fingerprint,
      signer: 'local',
      isDefault: isDefault,
    ),
  );

  /// The device the signer-device owner records for [id], read through the
  /// real store so an orphan row cannot hide behind a test double.
  Future<SignerDevice?> deviceOf(String id) async =>
      switch (await inventory.devices.read(id)) {
        Ok(:final value) => value,
        Err(:final failure) => throw StateError(
          'Signer device read failed: ${failure.runtimeType}',
        ),
      };

  Future<RegisteredWallet?> findWallet(String id) async =>
      switch (await inventory.inventory.findWallet(id)) {
        Ok(:final value) => value,
        Err(:final failure) => throw StateError(
          'Wallet lookup failed: ${failure.runtimeType}',
        ),
      };

  setUp(() async {
    logDirectory = await Directory.systemTemp.createTemp('wallet-delete-log-');
    log = Logger.replace(directory: logDirectory);
    storage = FakeSecureStoragePlatform()..install();
    secrets = Secrets(
      authority: unlockedSessionAuthority(),
      scratchDirectory: () async => logDirectory.path,
    );
    final stored = await secrets.import(
      words: words,
      language: Language.english,
    );
    fingerprint = switch (stored) {
      Ok(:final value) => value.id.hex,
      Err(:final failure) => throw StateError(
        'Seed import failed: ${failure.runtimeType}',
      ),
    };
    walletId = walletIdFor(fingerprint);
    seedKey = 'seed_$fingerprint';

    proofs = _Proofs()..verified.add(Fingerprint(fingerprint));
    inventory = await InventoryFixture.open(backupVerification: proofs);
    native = FakeNativeStores();
    swaps = FakeSwapStore();
    orders = _MockOrderSwaps();
    when(
      () => orders.getPendingOrders(),
    ).thenAnswer((_) async => const Ok<List<OrderSwapRecord>, SwapFailure>([]));
    references = SeedReferences.forInventory(
      inventory.inventory,
      admission: SqliteParentCustodyAdmission(
        directory: () async => inventory.directory.path,
        mayCreate: true,
      ),
      backupVerification: proofs,
      nativeStores: native,
      dependencies: const NoCustodyDependencies(),
    )..registerCleanup(inventory.devices);
    usecase = DeleteWalletUsecase(
      inventory: inventory.inventory,
      swaps: swaps,
      orders: orders,
      references: references,
      secrets: secrets,
    );
  });

  tearDown(() async {
    await inventory.close();
    await log.flush();
    await logDirectory.delete(recursive: true);
  });

  test(
    'a wallet deletion cannot use a session opened during its checks',
    () async {
      await registerLocal(walletId);
      when(() => orders.getPendingOrders()).thenAnswer((_) async {
        await inventory.inventory.lock();
        expect(await inventory.inventory.authenticate(''), isA<Ok>());
        return const Ok([]);
      });

      final result = await usecase.execute(walletId);

      expect((result as Err).failure, isA<WalletDetailsUnavailableFailure>());
      expect(await findWallet(walletId), isNotNull);
      expect(native.released, isEmpty);
    },
  );

  group('deletes a wallet', () {
    test('and deletes only its signer device association', () async {
      const other = "wpkh([A1B2C3D4/84h/0h/0h])";
      await inventory.register(
        walletRow(
          id: walletId,
          masterFingerprint: fingerprint,
          secretFingerprint: fingerprint,
          signer: 'local',
        ),
        device: SignerDevice.coldcardQ,
      );
      await inventory.register(
        walletRow(id: other, masterFingerprint: 'A1B2C3D4'),
        device: SignerDevice.ledgerNanoX,
      );

      final result = await usecase.execute(walletId);

      expect(result, isA<Ok<void, WalletDetailsFailure>>());
      expect(await deviceOf(walletId), isNull);
      // The deleted wallet's row is the only one removed.
      expect(await deviceOf(other), SignerDevice.ledgerNanoX);
    });

    test(
      'and keeps the signer device until the store deletion is confirmed',
      () async {
        await inventory.register(
          walletRow(
            id: walletId,
            masterFingerprint: fingerprint,
            secretFingerprint: fingerprint,
            signer: 'local',
          ),
          device: SignerDevice.coldcardQ,
        );
        native.releaseOutcome = (_) => const Err(NativeUnavailable());

        final result = await usecase.execute(walletId);

        // The removal the user asked for is done; the store deletion is not
        // confirmed, so the association outlives it and is retried with it.
        expect(result, isA<Ok<void, WalletDetailsFailure>>());
        expect(await findWallet(walletId), isNull);
        expect(await deviceOf(walletId), SignerDevice.coldcardQ);
        native.releaseOutcome = null;
        expect(await references.completeDeletions(secrets), isA<Ok>());
        expect(await deviceOf(walletId), isNull);
      },
    );

    test('and trashes the seed no remaining wallet references', () async {
      await registerLocal(walletId);

      final result = await usecase.execute(walletId);

      expect(result, isA<Ok<void, WalletDetailsFailure>>());
      expect(await findWallet(walletId), isNull);
      expect(native.released.single.id, walletId);
      expect(native.released.single.network, 'bitcoinMainnet');
      expect(storedSeeds(), isEmpty);
      expect(await deletionLog(), [
        'Wallet deleted outcome=ok',
        'Seed deleted source=custody',
      ]);
    });

    test('and keeps the seed a second local wallet still uses', () async {
      await registerLocal(walletId);
      await registerLocal(walletIdFor(fingerprint, purpose: 49));

      final result = await usecase.execute(walletId);

      expect(result, isA<Ok<void, WalletDetailsFailure>>());
      expect(storedSeeds(), [seedKey]);
      expect(await deletionLog(), ['Wallet deleted outcome=ok']);
    });

    test(
      'and keeps the seed for a custody reference in another case',
      () async {
        // The deleted row spells its reference in uppercase — a legacy row —
        // and the surviving local wallet in lowercase. The custody query
        // normalizes both, so the survivor still protects the seed.
        await registerLocal(walletId, secret: fingerprint.toUpperCase());
        await registerLocal(walletIdFor(fingerprint, purpose: 44));

        final result = await usecase.execute(walletId);

        expect(result, isA<Ok<void, WalletDetailsFailure>>());
        expect(storedSeeds(), [seedKey]);
        expect(await deletionLog(), ['Wallet deleted outcome=ok']);
      },
    );

    test(
      'and trashes the seed a watch-only origin alone still names',
      () async {
        // The #2634 class: a Coldcard watch-only imported from the same seed
        // shows its origin but never held it. Counting it as a user left the
        // seed orphaned, and the very words on paper became unimportable.
        await registerLocal(walletId);
        await inventory.register(
          walletRow(
            id: walletIdFor(fingerprint, purpose: 44),
            masterFingerprint: fingerprint.toUpperCase(),
            purpose: 44,
          ),
        );

        final result = await usecase.execute(walletId);

        expect(result, isA<Ok<void, WalletDetailsFailure>>());
        expect(storedSeeds(), isEmpty);
        expect(await deletionLog(), [
          'Wallet deleted outcome=ok',
          'Seed deleted source=custody',
        ]);
      },
    );

    test('and never looks a seed up for a watch-only wallet', () async {
      const id = "wpkh([A1B2C3D4/84h/0h/0h])";
      await inventory.register(
        walletRow(id: id, masterFingerprint: 'A1B2C3D4'),
      );

      await expectLater(usecase.execute(id), completes);

      expect(native.released.single.id, id);
      expect(storedSeeds(), [seedKey]);
      expect(await deletionLog(), ['Wallet deleted outcome=ok']);
    });

    test('and completes when the seed cleanup itself fails', () async {
      await registerLocal(walletId);
      // The cleanup is best effort: a keystore that refuses the delete leaves
      // an orphan entry, never a wallet the user could not remove.
      storage.scriptedWrites.add(Exception('keystore refused the delete'));

      await expectLater(usecase.execute(walletId), completes);

      expect(await findWallet(walletId), isNull);
      expect(storedSeeds(), [seedKey]);
    });

    test('and keeps the seed that has no tested backup', () async {
      await registerLocal(walletId);
      proofs.verified.clear();

      final result = await usecase.execute(walletId);

      // The wallet deletion the user asked for still succeeds; the seed stays,
      // because without a tested backup those words exist nowhere else.
      expect(result, isA<Ok<void, WalletDetailsFailure>>());
      expect(await findWallet(walletId), isNull);
      expect(storedSeeds(), [seedKey]);
      expect(await deletionLog(), ['Wallet deleted outcome=ok']);
    });

    test('and keeps the seed when the backup state cannot be read', () async {
      await registerLocal(walletId);
      proofs.unreadable = true;

      final result = await usecase.execute(walletId);

      expect(result, isA<Ok<void, WalletDetailsFailure>>());
      expect(await findWallet(walletId), isNull);
      expect(storedSeeds(), [seedKey]);
      expect(await deletionLog(), ['Wallet deleted outcome=ok']);
    });
  });

  group('gives the same outcome whatever another view holds', () {
    test('and deletes nothing physical while a hidden view lists the '
        'wallet', () async {
      await registerLocal(walletId);
      // Another view, which this session never opens, lists the same wallet.
      await inventory.inventory.shareWalletWithViewForTesting(
        view: 'hidden',
        walletId: walletId,
      );

      final result = await usecase.execute(walletId);

      // The same outcome as the installation without it (see above): only
      // the physical deletion waits for the last holder.
      expect(result, isA<Ok<void, WalletDetailsFailure>>());
      expect(await findWallet(walletId), isNull);
      expect(native.released, isEmpty);
      expect(storedSeeds(), [seedKey]);
      expect(await deletionLog(), ['Wallet deleted outcome=ok']);
    });

    test('and keeps every store while a dependency is unknown', () async {
      await registerLocal(walletId);
      final unwired = DeleteWalletUsecase(
        inventory: inventory.inventory,
        swaps: swaps,
        orders: orders,
        references: SeedReferences.forInventory(
          inventory.inventory,
          admission: references.admission,
          backupVerification: proofs,
          nativeStores: native,
        ),
        secrets: secrets,
      );

      final result = await unwired.execute(walletId);

      expect(result, isA<Ok<void, WalletDetailsFailure>>());
      expect(await findWallet(walletId), isNull);
      expect(native.released, isEmpty);
      expect(storedSeeds(), [seedKey]);
      // Once the dependencies answer, the recorded deletions complete.
      expect(await references.completeDeletions(secrets), isA<Ok>());
      expect(native.released.single.id, walletId);
      expect(storedSeeds(), isEmpty);
    });
  });

  group('keeps the seed and refuses unsafe deletions', () {
    test('for a pending Exchange order sending from the wallet', () async {
      await registerLocal(walletId);
      when(() => orders.getPendingOrders())
          .thenAnswer((_) async => Ok([_order(sourceWalletId: walletId)]));

      final result = await usecase.execute(walletId);

      expect(_failureOf(result), isA<WalletDetailsOngoingSwapsFailure>());
      expect(await findWallet(walletId), isNotNull);
      expect(native.released, isEmpty);
      expect(storedSeeds(), [seedKey]);
    });

    test('for a pending Exchange order paying into the wallet', () async {
      await registerLocal(walletId);
      when(() => orders.getPendingOrders())
          .thenAnswer((_) async => Ok([_order(destinationWalletId: walletId)]));

      final result = await usecase.execute(walletId);

      expect(_failureOf(result), isA<WalletDetailsOngoingSwapsFailure>());
      expect(native.released, isEmpty);
    });

    test('when the pending orders cannot be read', () async {
      await registerLocal(walletId);
      when(() => orders.getPendingOrders()).thenAnswer(
        (_) async => const Err(SwapStorageFailure('database unavailable')),
      );

      final result = await usecase.execute(walletId);

      final failure = _failureOf(result);
      expect(failure, isA<WalletDetailsUnavailableFailure>());
      // The swap feature's reason stays in the log; the wallet family carries
      // only its own wording.
      expect(failure.logMessage, contains('pending order check'));
      expect(failure.logMessage, isNot(contains('database unavailable')));
      expect(native.released, isEmpty);
      expect(storedSeeds(), [seedKey]);
    });

    test('for a default wallet, before the swap and native stages', () async {
      await registerLocal(walletId, isDefault: true);

      final result = await usecase.execute(walletId);

      expect(_failureOf(result), isA<WalletDetailsDefaultFailure>());
      expect(swaps.ongoingQueries, isEmpty);
      expect(native.released, isEmpty);
      expect(await findWallet(walletId), isNotNull);
      expect(storedSeeds(), [seedKey]);
    });

    test('when the wallet is not registered', () async {
      final result = await usecase.execute(walletId);

      expect(_failureOf(result), isA<WalletDetailsNotFoundFailure>());
      expect(swaps.ongoingQueries, isEmpty);
      expect(native.released, isEmpty);
      expect(storedSeeds(), [seedKey]);
    });

    test('when the inventory cannot be read', () async {
      await registerLocal(walletId);
      inventory.inventory.lock();

      final result = await usecase.execute(walletId);

      expect(_failureOf(result), isA<WalletDetailsUnavailableFailure>());
      expect(native.released, isEmpty);
      expect(storedSeeds(), [seedKey]);
    });

    test('for an ongoing swap on the wallet', () async {
      await registerLocal(walletId);
      swaps.ongoingOutcome = Ok([_swap()]);

      final result = await usecase.execute(walletId);

      expect(_failureOf(result), isA<WalletDetailsOngoingSwapsFailure>());
      expect(swaps.ongoingQueries, [walletId]);
      expect(native.released, isEmpty);
      expect(await findWallet(walletId), isNotNull);
      expect(storedSeeds(), [seedKey]);
    });

    test('when the swap store cannot be read', () async {
      await registerLocal(walletId);
      swaps.ongoingOutcome = const Err(SwapsStorageFailure('db locked'));

      final result = await usecase.execute(walletId);

      final failure = _failureOf(result);
      expect(failure, isA<WalletDetailsUnavailableFailure>());
      expect(failure.logMessage, contains('ongoing swap check'));
      expect(native.released, isEmpty);
      expect(storedSeeds(), [seedKey]);
    });

    test('when the inventory removal fails', () async {
      await registerLocal(walletId);
      // The inventory locks after the checks, so the removal itself fails:
      // nothing is deleted.
      swaps.onOngoing = inventory.inventory.lock;

      final result = await usecase.execute(walletId);

      final failure = _failureOf(result);
      expect(failure, isA<WalletDetailsUnavailableFailure>());
      expect(failure.logMessage, 'inventory');
      expect(native.released, isEmpty);
      expect(storedSeeds(), [seedKey]);
    });

    test('when another custody owner still references the seed', () async {
      await registerLocal(walletId);
      final owner = FakeSeedOwner(() async => Ok({Fingerprint(fingerprint)}));
      references.register(owner);

      final result = await usecase.execute(walletId);

      expect(result, isA<Ok<void, WalletDetailsFailure>>());
      expect(owner.reads, 1);
      expect(storedSeeds(), [seedKey]);
      expect(await deletionLog(), [
        'Wallet deleted outcome=ok',
        'Seed deletion kept reason=ParentCustodyReferencedFailure',
      ]);
    });

    test('when another custody owner cannot prove its references', () async {
      await registerLocal(walletId);
      final owner = FakeSeedOwner(
        () async => const Err(SeedReferencesUnavailable()),
      );
      references.register(owner);

      final result = await usecase.execute(walletId);

      expect(result, isA<Ok<void, WalletDetailsFailure>>());
      expect(storedSeeds(), [seedKey]);
      expect(await deletionLog(), [
        'Wallet deleted outcome=ok',
        'Seed deletion kept reason=ParentCustodyInventoryFailure',
      ]);
    });

    test('when another custody owner throws', () async {
      await registerLocal(walletId);
      final owner = FakeSeedOwner(() async => throw Exception('unavailable'));
      references.register(owner);

      final result = await usecase.execute(walletId);

      expect(result, isA<Ok<void, WalletDetailsFailure>>());
      expect(storedSeeds(), [seedKey]);
      expect(await deletionLog(), [
        'Wallet deleted outcome=ok',
        'Seed deletion kept reason=ParentCustodyInventoryFailure',
      ]);
    });

    test(
      'when a local row outside the readable ids still names the seed',
      () async {
        // Re-added coverage: a local wallet whose id/origin is not decodable —
        // a legacy row the registration reader refuses — still holds the seed,
        // and the custody query must not trust decoded identities to notice.
        await registerLocal(walletId);
        await inventory.register(
          walletRow(
            id: 'invalid origin',
            masterFingerprint: fingerprint,
            secretFingerprint: fingerprint,
            signer: 'local',
          ),
        );

        final result = await usecase.execute(walletId);

        expect(result, isA<Ok<void, WalletDetailsFailure>>());
        expect(storedSeeds(), [seedKey]);
        expect(await findWallet('invalid origin'), isNotNull);
        expect(
          await inventory.inventory.readWallet('invalid origin'),
          isA<Err<WalletRegistration, SecretFailure>>().having(
            (read) => read.failure,
            'failure',
            isA<UnreadableWalletFailure>(),
          ),
        );
      },
    );

    test('when a local row carries an unusable custody reference', () async {
      await registerLocal(walletId);
      // No registration accepts such a reference: a damaged file's row.
      await inventory.inventory.insertWalletInViewForTesting(
        view: 'all',
        wallet: walletRow(
          id: 'invalid origin',
          masterFingerprint: 'NOT-A-FP',
          secretFingerprint: 'NOT-A-FP',
          signer: 'local',
        ),
      );

      final result = await usecase.execute(walletId);

      expect(result, isA<Ok<void, WalletDetailsFailure>>());
      expect(storedSeeds(), [seedKey]);
      expect(await deletionLog(), [
        'Wallet deleted outcome=ok',
        'Seed deletion kept reason=ParentCustodyInventoryFailure',
      ]);
    });
  });
}

WalletDetailsFailure _failureOf(Result<void, WalletDetailsFailure> result) =>
    switch (result) {
      Err(:final failure) => failure,
      Ok() => fail('expected a refusal'),
    };

OrderSwapRecord _order({String? sourceWalletId, String? destinationWalletId}) =>
    OrderSwapRecord(
      localId: 'local-1',
      purpose: OrderSwapPurpose.sendLightning,
      network: LiquidNetwork.testnet,
      inNetwork: OrderSwapNetwork.liquid,
      outNetwork: OrderSwapNetwork.lightning,
      isInAmountFixed: false,
      requestedAmountSat: BigInt.from(1000),
      sourceWalletId: sourceWalletId,
      destinationWalletId: destinationWalletId,
      destination: 'invoice',
      fallback: 'fallback',
      createdAt: DateTime.utc(2026),
      localStatus: OrderSwapLocalStatus.creationUnknown,
    );

Swap _swap() => Swap.lnReceive(
  id: 'swap-1',
  keyIndex: 0,
  type: SwapType.lightningToLiquid,
  status: SwapStatus.pending,
  network: LiquidNetwork.testnet,
  creationTime: DateTime.utc(2026),
  receiveWalletId: 'wallet-1',
  invoice: 'lnbc1',
);
