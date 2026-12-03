import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/custody.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart';

import 'package:secrets/src/data/deletion_intent_repository.dart';

import 'support/view_fixture.dart';

/// Native stores that record what the coordinator deletes.
final class _Stores implements NativeStoreRelease {
  final released = <String>[];
  Future<void> Function()? during;

  @override
  Future<Result<void, Failure>> release(
    String walletId,
    String network, {
    required Future<bool> Function() stillReleased,
  }) async {
    await during?.call();
    if (!await stillReleased()) return const Err(_Kept());
    released.add(walletId);
    return const Ok(null);
  }
}

final class _Kept extends Failure {
  const _Kept() : super('kept');
}

final class _None implements CustodyDependencies {
  const _None();

  @override
  Future<CustodyHold> wallet(String walletId, NetworkEnv network) async =>
      CustodyHold.none;

  @override
  Future<CustodyHold> seed(Fingerprint seed) async => CustodyHold.none;
}

void main() => multiViewSuite(_suite);

/// A seed another view holds is referenced, with or without a wallet of it.
void _suite() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;
  late SessionAuthority authority;
  late SecretsInventory inventory;
  late Secrets secrets;
  late OpenedViews opened;
  late SeedReferences references;
  late _Stores stores;
  late Fingerprint seed;
  late RegisteredWallet mine;

  setUp(() async {
    fixture = await ViewFixture.create();
    authority = SessionAuthority();
    final proofs = ViewProofs();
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
    references = SeedReferences.forInventory(
      inventory,
      admission: SqliteParentCustodyAdmission(
        directory: () async => fixture.directory.path,
        mayCreate: true,
      ),
      backupVerification: proofs,
      nativeStores: stores,
      dependencies: const _None(),
    );
    await inventory.lock();
    opened = present(ok(await inventory.authenticate('')).views);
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

  test('removing the last wallet of a seed another view holds leaves the '
      'seed referenced and its words stored', () async {
    final work = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Work', secrets: {seed}),
    );
    // Work keeps the seed without listing its wallet.
    await fixture.sqlWhileOpen(inventory, [
      "DELETE FROM wallet_members WHERE view_id = '${work.id.value}'",
    ]);
    ok(
      await inventory.removeWallet(
        mine.id,
        session: present(inventory.foregroundSession.capture()),
      ),
    );

    final deleted = await references.deleteUnreferenced(secrets, seed);
    expect(
      (deleted as Err).failure,
      isA<ParentCustodyReferencedFailure>(),
      reason: 'the view Work still holds the seed',
    );
    ok(await opened.activate(work.id, session: present(authority.current)));
    expect(ok(await secrets.fetch(seed)).id, seed);
  });

  test('a recorded derivation keeps its parent without any membership', () async {
    final child = ok(
      await inventory.reserveHexDerivation(parent: seed, length: 16),
    );
    await fixture.sqlWhileOpen(inventory, [
      'DELETE FROM wallet_members',
      'DELETE FROM wallets',
      'DELETE FROM view_members',
    ]);

    final result = await references.deleteUnreferenced(secrets, seed);

    expect(result, isA<Err<void, ParentCustodyFailure>>());
    expect((result as Err).failure, isA<ParentCustodyReferencedFailure>());
    await fixture.sqlWhileOpen(inventory, [
      "INSERT INTO view_members (view_id, member) VALUES ('all', 'secret:${seed.hex}')",
    ]);
    expect(ok(await secrets.fetch(seed)).id, seed);
    expect(ok(await inventory.listDerivations()).single.path, child.path);
  });

  test('a seed only the view in use held is still deleted with its last '
      'wallet', () async {
    ok(
      await inventory.removeWallet(
        mine.id,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    ok(await references.completeDeletions(secrets));
    expect(stores.released, [mine.id]);
    expect(
      (await secrets.fetch(seed) as Err).failure,
      isA<SecretNotFoundFailure>(),
    );
  });

  Future<List<PendingDeletion>> pending() async =>
      ok(await inventory.pendingDeletions());

  test('removing a wallet a hidden view lists is the same removal, and '
      'deletes nothing physical', () async {
    final watch = viewWallet('watch');
    ok(
      await inventory.registerWallet(
        watch,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    final hidden = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Hidden', secrets: {seed}, publicWallets: {watch.id}),
    );
    for (final id in [mine.id, watch.id]) {
      ok(
        await inventory.removeWallet(
          id,
          session: present(inventory.foregroundSession.capture()),
        ),
      );
    }
    expect(await pending(), isEmpty, reason: 'the hidden view holds both');
    ok(await references.completeDeletions(secrets));
    expect(stores.released, isEmpty);
    ok(await opened.activate(hidden.id, session: present(authority.current)));
    expect(ok(await inventory.findWallet(mine.id)), isNotNull);
    expect(ok(await secrets.fetch(seed)).id, seed);
  });

  test('a view made while a store is being deleted never lists that '
      'wallet', () async {
    final watch = viewWallet('watch');
    ok(
      await inventory.registerWallet(
        watch,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    ok(
      await inventory.removeWallet(
        watch.id,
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
    // Made from the view in use while the deletion runs: it waits, and the
    // view in use no longer lists the wallet it could have copied.
    final made = opened
        .administration(present(inventory.foregroundSession.capture()))
        .create(name: 'Late', publicWallets: {watch.id});
    release.complete();
    ok(await cleanup);
    expect(stores.released, [watch.id]);
    expect((await made as Err).failure, isA<SecretNotFoundFailure>());
    expect(await pending(), isEmpty);
  });
}
