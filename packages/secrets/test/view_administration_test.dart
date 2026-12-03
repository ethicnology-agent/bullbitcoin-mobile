import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

void main() => multiViewSuite(_suite);

void _suite() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('generation', generationTests);

  late ViewFixture fixture;
  late SessionAuthority authority;
  late SecretsInventory inventory;
  late Secrets secrets;
  late OpenedViews opened;
  late Fingerprint seed;

  Future<List<String>> names() async =>
      opened.views.map((view) => view.name).toList();

  setUp(() async {
    fixture = await ViewFixture.create();
    authority = SessionAuthority();
    inventory = ok(
      await SecretsInventory.open(
        file: fixture.file,
        admission: fixture.admission,
        authority: authority,
      ),
    );
    secrets = Secrets(
      scratchDirectory: () async => fixture.directory.path,
      authority: authority,
    );
    await inventory.lock();
    opened = present(ok(await inventory.authenticate('')).views);
    seed = ok(await secrets.generate()).id;
    ok(
      await inventory.registerProvedWalletForTesting(
        viewWallet('mine', signer: 'local', fingerprint: seed.hex),
      ),
    );
    ok(await inventory.registerProvedWalletForTesting(viewWallet('watch')));
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  test('a new view holds only what the view in use already holds', () async {
    final created = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: '  Work ', secrets: {seed}),
    );
    expect(created.name, 'Work');
    expect(await names(), ['All', 'Work']);
    final foreign = present(Fingerprint.tryParse('deadbeef'));
    final refused = await opened
        .administration(present(inventory.foregroundSession.capture()))
        .create(name: 'Other', secrets: {foreign});
    expect((refused as Err).failure, isA<SecretNotFoundFailure>());
    expect(await names(), ['All', 'Work']);
    expect(
      (await opened
                  .administration(
                    present(inventory.foregroundSession.capture()),
                  )
                  .create(name: '   ')
              as Err)
          .failure,
      isA<InvalidViewNameFailure>(),
    );
  });

  test('only opened views can be named, renamed or deleted', () async {
    const ghost = ViewId('ghost');
    expect(
      (await opened
                  .administration(
                    present(inventory.foregroundSession.capture()),
                  )
                  .rename(ghost, 'x')
              as Err)
          .failure,
      isA<ViewNotOpenFailure>(),
    );
    expect(
      (await opened
                  .administration(
                    present(inventory.foregroundSession.capture()),
                  )
                  .delete(ghost)
              as Err)
          .failure,
      isA<ViewNotOpenFailure>(),
    );
    expect(
      (await opened
                  .administration(
                    present(inventory.foregroundSession.capture()),
                  )
                  .attach(seed, to: ghost)
              as Err)
          .failure,
      isA<ViewNotOpenFailure>(),
    );
  });

  test('the last view and the view in use stay; a view whose seed has no '
      'tested backup stays too, whoever else holds the seed', () async {
    expect(
      (await opened
                  .administration(
                    present(inventory.foregroundSession.capture()),
                  )
                  .delete(const ViewId('all'))
              as Err)
          .failure,
      isA<ViewInUseFailure>(),
    );
    final work = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Work'),
    );
    ok(await opened.activate(work.id, session: present(authority.current)));
    expect(
      (await opened
                  .administration(
                    present(inventory.foregroundSession.capture()),
                  )
                  .delete(const ViewId('all'))
              as Err)
          .failure,
      isA<BackupVerifierUnboundFailure>(),
      reason: 'no verifier is bound here, so no backup can be proved',
    );
    ok(
      await opened.activate(
        const ViewId('all'),
        session: present(authority.current),
      ),
    );
    ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .delete(work.id),
    );
    expect(await names(), ['All']);
    // With one view left the installation keeps it.
    await inventory.lock();
    final again = present(ok(await inventory.authenticate('')).views);
    ok(
      await again.activate(
        const ViewId('all'),
        session: present(authority.current),
      ),
    );
  });

  test('a wallet another view lists leaves only the view it is removed '
      'from', () async {
    final work = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Work', secrets: {seed}),
    );
    final local = viewWallet('mine', signer: 'local', fingerprint: seed.hex);
    ok(
      await inventory.removeWallet(
        local.id,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    expect(ok(await inventory.findWallet(local.id)), isNull);
    ok(await opened.activate(work.id, session: present(authority.current)));
    expect(ok(await inventory.findWallet(local.id)), isNotNull);
    ok(
      await inventory.removeWallet(
        local.id,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    expect(ok(await inventory.findWallet(local.id)), isNull);
  });

  test('detaching a seed needs its tested backup, whoever else holds '
      'it', () async {
    for (final shared in [false, true]) {
      if (shared) {
        ok(
          await opened
              .administration(present(inventory.foregroundSession.capture()))
              .create(name: 'Work', secrets: {seed}),
        );
      }
      expect(
        (await opened
                    .administration(
                      present(inventory.foregroundSession.capture()),
                    )
                    .detach(seed)
                as Err)
            .failure,
        isA<BackupVerifierUnboundFailure>(),
      );
    }
  });

  test('attaching to a protected view needs the backup the guard asks '
      'for', () async {
    final work = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Work'),
    );
    await fixture.protect(work.id.value, '582039');
    final refused = await opened
        .administration(present(inventory.foregroundSession.capture()))
        .attach(seed, to: work.id);
    expect((refused as Err).failure, isA<BackupVerifierUnboundFailure>());
  });

  test('renaming moves the name and never the id', () async {
    final work = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Work'),
    );
    ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .rename(work.id, 'Play'),
    );
    expect(opened.views.singleWhere((view) => view.id == work.id).name, 'Play');
  });
}

/// A capability is the generation it was taken in.
void generationTests() {
  late ViewFixture fixture;
  late SessionAuthority authority;
  late SecretsInventory inventory;
  late Secrets secrets;

  setUp(() async {
    fixture = await ViewFixture.create();
    authority = SessionAuthority();
    inventory = ok(
      await SecretsInventory.open(
        file: fixture.file,
        admission: fixture.admission,
        authority: authority,
      ),
    );
    secrets = Secrets(
      scratchDirectory: () async => fixture.directory.path,
      authority: authority,
    );
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  test('an administration kept before a lock is refused after the next '
      'unlock', () async {
    final seed = ok(await secrets.generate()).id;
    ok(
      await inventory.registerProvedWalletForTesting(
        viewWallet('mine', signer: 'local', fingerprint: seed.hex),
      ),
    );
    final kept = present(inventory.openedViews)
        .administration(present(inventory.foregroundSession.capture()));
    await inventory.lock();
    ok(await inventory.authenticate(''));
    expect(await kept.create(name: 'Late'), isA<Err>());
    expect(await kept.detach(seed), isA<Err>());
    expect(present(inventory.openedViews).views.map((v) => v.name), [
      'All',
    ], reason: 'nothing was written by the stale capability');
  });

  test('an OpenedViews kept before a lock gives no administration after the '
      'next unlock', () async {
    final seed = ok(await secrets.generate()).id;
    ok(
      await inventory.registerProvedWalletForTesting(
        viewWallet('mine', signer: 'local', fingerprint: seed.hex),
      ),
    );
    final parent = present(inventory.openedViews);
    final beforeLock = present(inventory.foregroundSession.capture());
    await inventory.lock();
    expect(
      await parent.administration(beforeLock).create(name: 'Locked'),
      isA<Err>(),
    );
    ok(await inventory.authenticate(''));
    // The new session's generation is live; the parent belongs to the old.
    final fromParent = parent.administration(
      present(inventory.foregroundSession.capture()),
    );
    expect(await fromParent.create(name: 'Late'), isA<Err>());
    expect(await fromParent.detach(seed), isA<Err>());
    expect(await fromParent.rename(const ViewId('all'), 'Late'), isA<Err>());
    expect(present(inventory.openedViews).views.map((v) => v.name), [
      'All',
    ], reason: 'nothing was written through the old parent');
    expect(
      ok(
        await present(inventory.openedViews)
            .administration(present(inventory.foregroundSession.capture()))
            .create(name: 'Now'),
      ).name,
      'Now',
    );
  });

  test(
    'an administration kept before a view switch is refused after it',
    () async {
      final opened = present(inventory.openedViews);
      final kept = opened.administration(
        present(inventory.foregroundSession.capture()),
      );
      final other = ok(await kept.create(name: 'Other'));
      ok(await opened.activate(other.id, session: present(authority.current)));
      expect(await kept.create(name: 'Late'), isA<Err>());
      expect(
        ok(
          await opened
              .administration(present(inventory.foregroundSession.capture()))
              .create(name: 'Fresh'),
        ).name,
        'Fresh',
      );
    },
  );
}
