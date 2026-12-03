import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/custody.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/src/data/deletion_intent_repository.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

/// Native stores that record what the coordinator deletes.
final class _Stores implements NativeStoreRelease {
  final released = <String>[];
  Future<void> Function()? during;
  bool fail = false;

  @override
  Future<Result<void, Failure>> release(
    String walletId,
    String network, {
    required Future<bool> Function() stillReleased,
  }) async {
    await during?.call();
    if (fail || !await stillReleased()) return const Err(_Kept());
    released.add(walletId);
    return const Ok(null);
  }
}

final class _Kept extends Failure {
  const _Kept() : super('kept');
}

final class _Dependencies implements CustodyDependencies {
  CustodyHold hold = CustodyHold.none;

  @override
  Future<CustodyHold> wallet(String walletId, NetworkEnv network) async => hold;

  @override
  Future<CustodyHold> seed(Fingerprint seed) async => hold;
}

/// The custody coordinator completes recorded deletions once nothing holds
/// them, resumes exactly an interrupted one, and serializes with imports.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;
  late SessionAuthority authority;
  late SecretsInventory inventory;
  late Secrets secrets;
  late ViewProofs proofs;
  late _Stores stores;
  late _Dependencies dependencies;
  late ParentCustodyAdmissionPort admission;
  late SeedReferences references;
  late Fingerprint seed;
  late RegisteredWallet mine;

  setUp(() async {
    fixture = await ViewFixture.create();
    authority = SessionAuthority();
    proofs = ViewProofs();
    inventory = ok(
      await SecretsInventory.open(
        file: fixture.file,
        admission: fixture.admission,
        backupVerification: proofs,
        authority: authority,
      ),
    );
    secrets = Secrets(
      scratchDirectory: () async => fixture.directory.path,
      authority: authority,
    );
    stores = _Stores();
    dependencies = _Dependencies();
    admission = SqliteParentCustodyAdmission(
      directory: () async => fixture.directory.path,
      mayCreate: true,
    );
    references = SeedReferences.forInventory(
      inventory,
      admission: admission,
      backupVerification: proofs,
      nativeStores: stores,
      dependencies: dependencies,
    );
    await inventory.lock();
    ok(await inventory.authenticate(''));
    seed = ok(await secrets.generate()).id;
    mine = viewWallet('mine', signer: 'local', fingerprint: seed.hex);
    ok(
      await inventory.registerWallet(
        mine,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  Future<List<PendingDeletion>> pending() async =>
      ok(await inventory.pendingDeletions());

  Future<bool> stored() async => ok(await secrets.custodyPresent(seed));

  Future<ParentCustodyState> custodyState() async {
    final state = await admission.runExclusive(
      seed,
      (lease) async => lease.readState(),
    );
    return (state as Ok<ParentCustodyState, ParentCustodyFailure>).value;
  }

  Future<void> onLease(
    Result<void, ParentCustodyFailure> Function(ParentCustodyLease) step,
  ) async => expect(
    await admission.runExclusive(seed, (lease) async => step(lease)),
    isA<Ok<void, ParentCustodyFailure>>(),
  );

  test('removing the last wallet records its store and its seed, and '
      'completing deletes both', () async {
    ok(
      await inventory.removeWallet(
        mine.id,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    expect(await pending(), [
      (kind: walletNativeDeletion, identity: mine.id, network: mine.network),
      (kind: seedDeletion, identity: seed.hex, network: ''),
    ], reason: 'a store goes before the seed its row still references');
    expect(stores.released, isEmpty, reason: 'nothing physical yet');
    expect(await stored(), isTrue);

    ok(await references.completeDeletions(secrets));
    expect(stores.released, [mine.id]);
    expect(await stored(), isFalse);
    expect(await custodyState(), ParentCustodyState.deleted);
    expect(await pending(), isEmpty);
    // Idempotent: nothing is left to do.
    ok(await references.completeDeletions(secrets));
    expect(stores.released, [mine.id]);
  });

  test(
    'a seed without a tested backup stays in the view with its words',
    () async {
      proofs.missing.add(seed.hex);
      ok(
        await inventory.removeWallet(
          mine.id,
          session: present(inventory.foregroundSession.capture()),
        ),
      );
      expect(await pending(), [
        (kind: walletNativeDeletion, identity: mine.id, network: mine.network),
      ]);
      ok(await references.completeDeletions(secrets));
      expect(await stored(), isTrue);
      expect(ok(await secrets.list()).map((entry) => entry.id), contains(seed));
    },
  );

  test('an unknown or held dependency keeps the data, and a later '
      'completion deletes it', () async {
    ok(
      await inventory.removeWallet(
        mine.id,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    for (final hold in [CustodyHold.unknown, CustodyHold.held]) {
      dependencies.hold = hold;
      ok(await references.completeDeletions(secrets));
      expect(stores.released, isEmpty);
      expect(await stored(), isTrue);
      expect(await pending(), hasLength(2));
    }
    dependencies.hold = CustodyHold.none;
    ok(await references.completeDeletions(secrets));
    expect(stores.released, [mine.id]);
    expect(await stored(), isFalse);
  });

  test('importing the wallet again cancels its deletions before any '
      'adoption', () async {
    ok(
      await inventory.removeWallet(
        mine.id,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    expect(await pending(), hasLength(2));
    ok(
      await inventory.registerWallet(
        mine,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    expect(await pending(), isEmpty);
    ok(await references.completeDeletions(secrets));
    expect(stores.released, isEmpty);
    expect(await stored(), isTrue);
  });

  group('resumes exactly an interrupted deletion', () {
    setUp(
      () async => ok(
        await inventory.removeWallet(
          mine.id,
          session: present(inventory.foregroundSession.capture()),
        ),
      ),
    );

    test('after the intent commit, in a new process', () async {
      await inventory.close();
      inventory = ok(
        await SecretsInventory.open(
          file: fixture.file,
          admission: fixture.admission,
          backupVerification: proofs,
          authority: authority,
        ),
      );
      await inventory.lock();
      ok(await inventory.authenticate(''));
      final restarted = SeedReferences.forInventory(
        inventory,
        admission: admission,
        backupVerification: proofs,
        nativeStores: stores,
        dependencies: dependencies,
      );
      ok(await restarted.completeDeletions(secrets));
      expect(await stored(), isFalse);
      expect(stores.released, [mine.id]);
      expect(await pending(), isEmpty);
    });

    test('after the deleting mark, before the words are trashed', () async {
      await onLease((lease) => lease.markDeleting());
      ok(await references.completeDeletions(secrets));
      expect(await stored(), isFalse);
      expect(await custodyState(), ParentCustodyState.deleted);
      expect(await pending(), isEmpty);
    });

    test('after the words are trashed, before the deleted mark', () async {
      await onLease((lease) => lease.markDeleting());
      ok(await secrets.custodyTrash(seed));
      ok(await references.completeDeletions(secrets));
      expect(await custodyState(), ParentCustodyState.deleted);
      expect(await pending(), isEmpty);
    });

    test('after the deleted mark, before the intent is forgotten', () async {
      await onLease((lease) => lease.markDeleting());
      ok(await secrets.custodyTrash(seed));
      await onLease((lease) => lease.markDeleted());
      ok(await references.completeDeletions(secrets));
      expect(await pending(), isEmpty);
    });

    test('after the native deletion, before the intent is forgotten', () async {
      stores.fail = true;
      ok(await references.completeDeletions(secrets));
      expect(
        await pending(),
        contains((
          kind: walletNativeDeletion,
          identity: mine.id,
          network: mine.network,
        )),
        reason: 'an unconfirmed native deletion stays recorded',
      );
      expect(await stored(), isTrue, reason: 'its row still names the seed');
      stores.fail = false;
      ok(await references.completeDeletions(secrets));
      expect(stores.released, [mine.id]);
      expect(await pending(), isEmpty);
    });
  });

  test('an import waits for a running cleanup and never interleaves with '
      'it', () async {
    ok(
      await inventory.removeWallet(
        mine.id,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    final entered = Completer<void>();
    final release = Completer<void>();
    stores.during = () async {
      entered.complete();
      await release.future;
    };
    final cleanup = references.completeDeletions(secrets);
    await entered.future;
    var imported = false;
    final import = inventory
        .registerWallet(
          mine,
          session: present(inventory.foregroundSession.capture()),
        )
        .then((result) {
          imported = true;
          return result;
        });
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(imported, isFalse, reason: 'the import waits for the cleanup');
    release.complete();
    ok(await cleanup);
    ok(await import);
    // The import came after: the wallet is listed again and nothing it holds
    // is recorded for deletion; its words were already gone, so the next
    // import of them restores them.
    expect(ok(await inventory.findWallet(mine.id)), isNotNull);
    expect(await pending(), isEmpty);
  });

  test('a holder check that cannot be read keeps the deletion for a later '
      'retry, never cancels it', () async {
    ok(
      await inventory.removeWallet(
        mine.id,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    // The memberships cannot be read for a while.
    await fixture.sqlWhileOpen(inventory, [
      'ALTER TABLE wallet_members RENAME TO wallet_members_away',
    ]);
    ok(await references.completeDeletions(secrets));
    expect(stores.released, isEmpty);
    expect(
      await pending(),
      contains((
        kind: walletNativeDeletion,
        identity: mine.id,
        network: mine.network,
      )),
      reason: 'unknown is not held: the deletion stays recorded',
    );
    await fixture.sqlWhileOpen(inventory, [
      'ALTER TABLE wallet_members_away RENAME TO wallet_members',
    ]);
    ok(await references.completeDeletions(secrets));
    expect(stores.released, [mine.id]);
    expect(await pending(), isEmpty);
  });

  test('a dependency that appears while the store waits for its writer '
      'lock keeps the store', () async {
    ok(
      await inventory.removeWallet(
        mine.id,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    stores.during = () async => dependencies.hold = CustodyHold.held;
    ok(await references.completeDeletions(secrets));
    expect(stores.released, isEmpty);
    expect(
      await pending(),
      contains((
        kind: walletNativeDeletion,
        identity: mine.id,
        network: mine.network,
      )),
    );
  });

  test('the shared row keeps the wallet\'s descriptors until its store is '
      'deleted, across a restart', () async {
    ok(
      await inventory.removeWallet(
        mine.id,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    dependencies.hold = CustodyHold.held;
    ok(await references.completeDeletions(secrets));
    expect(await fixture.walletRowIds(), [mine.id]);

    await inventory.close();
    inventory = ok(
      await SecretsInventory.open(
        file: fixture.file,
        admission: fixture.admission,
        backupVerification: proofs,
        authority: authority,
      ),
    );
    await inventory.lock();
    ok(await inventory.authenticate(''));
    dependencies.hold = CustodyHold.none;
    final resumed = SeedReferences.forInventory(
      inventory,
      admission: admission,
      backupVerification: proofs,
      nativeStores: stores,
      dependencies: dependencies,
    );
    ok(await resumed.completeDeletions(secrets));
    expect(stores.released, [mine.id]);
    expect(await fixture.walletRowIds(), isEmpty);
    expect(await stored(), isFalse, reason: 'the seed goes in the same pass');
    expect(await pending(), isEmpty);
  });

  InstallationCustodyDependencies exchangeDependencies(
    Future<Result<bool, Failure>> Function(Set<NetworkEnv>) exchange,
  ) => InstallationCustodyDependencies(
    walletsForSeed: inventory.recoveryWalletIdsForSeed,
    networksForSeed: inventory.recoveryNetworksForSeed,
    silent: (_) async => CustodyHold.none,
    swaps: (_) async => CustodyHold.none,
    payjoin: (_) async => const Ok(false),
    arkFunding: () => null,
    arkRemainsUnprovisioned: () async => true,
    exchange: exchange,
  );

  test(
    'partial legacy attribution keeps the seed when mainnet history is unknown',
    () async {
      // Only the testnet wallet survived the old deletion. This inventory
      // predates the receipt proving that custody networks were tracked.
      await fixture.sqlWhileOpen(inventory, [
        "DELETE FROM seed_custody_networks WHERE fingerprint = ''",
      ]);
      final checks = <Set<NetworkEnv>>[];
      final custody = exchangeDependencies((networks) async {
        checks.add(networks);
        return networks.isEmpty || networks.contains(NetworkEnv.mainnet)
            ? const Err(_Kept())
            : const Ok(false);
      });
      final legacyReferences = SeedReferences.forInventory(
        inventory,
        admission: admission,
        backupVerification: proofs,
        nativeStores: stores,
        dependencies: custody,
      );
      ok(
        await inventory.removeWallet(
          mine.id,
          session: present(inventory.foregroundSession.capture()),
        ),
      );

      ok(await legacyReferences.completeDeletions(secrets));

      expect(await stored(), isTrue);
      expect(stores.released, [mine.id]);
      expect(await pending(), [
        (kind: seedDeletion, identity: seed.hex, network: ''),
      ]);
      expect(checks.last, isEmpty, reason: 'the seed must check both backends');
    },
  );

  test(
    'unions current and deleted wallet networks until the seed is deleted',
    () async {
      final mainnet = viewWallet(
        'mainnet',
        signer: 'local',
        fingerprint: seed.hex,
        network: BitcoinNetwork.mainnet.persistenceCode,
      );
      final session = present(inventory.foregroundSession.capture());
      ok(await inventory.registerWallet(mainnet, session: session));
      ok(await inventory.removeWallet(mainnet.id, session: session));
      ok(await references.completeDeletions(secrets));

      expect(await fixture.walletRowIds(), [mine.id]);
      expect(ok(await inventory.recoveryNetworksForSeed(seed)), {
        NetworkEnv.mainnet,
        NetworkEnv.testnet,
      });

      ok(await inventory.removeWallet(mine.id, session: session));
      ok(await references.completeDeletions(secrets));
      expect(await fixture.walletRowIds(), isEmpty);
      expect(await stored(), isFalse);
      expect(ok(await inventory.recoveryNetworksForSeed(seed)), isEmpty);
    },
  );

  test('a custody network read error yields an unknown hold', () async {
    final custody = exchangeDependencies((_) async {
      fail('exchange must not clear a failed network read');
    });
    await fixture.sqlWhileOpen(inventory, [
      'ALTER TABLE seed_custody_networks RENAME TO custody_networks_away',
    ]);

    expect(await inventory.recoveryNetworksForSeed(seed), isA<Err>());
    expect(await custody.seed(seed), CustodyHold.unknown);
  });

  test('a seed with recorded BIP85 children is held like one with a '
      'membership', () async {
    await fixture.sqlWhileOpen(inventory, [
      'INSERT INTO derivations (parent_fingerprint, path, application, '
          "status, alias) VALUES ('${seed.hex}', '128169h/39h/0h/12h/0h', "
          "'bip39', 'active', NULL)",
    ]);
    ok(
      await inventory.removeWallet(
        mine.id,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    ok(
      await inventory.releaseSeed(
        seed,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    ok(await references.completeDeletions(secrets));
    expect(stores.released, [mine.id]);
    expect(
      await stored(),
      isTrue,
      reason: 'its children are re-derived from it',
    );
    expect(await pending(), isEmpty);
  });
}
