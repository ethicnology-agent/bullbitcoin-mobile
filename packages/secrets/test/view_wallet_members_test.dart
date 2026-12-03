import 'package:secrets/custody.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

void main() => multiViewSuite(_suite);

/// A view lists a wallet only through its own membership, which keeps that
/// view's label, birthday and default flag.
void _suite() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const words = [
    'abandon', 'abandon', 'abandon', 'abandon', 'abandon', 'abandon', //
    'abandon', 'abandon', 'abandon', 'abandon', 'abandon', 'about',
  ];

  late ViewFixture fixture;
  late SessionAuthority authority;
  late SecretsInventory inventory;
  late Secrets secrets;
  late OpenedViews opened;
  late Fingerprint seed;
  late RegisteredWallet mine;
  final watch = viewWallet('watch');
  late CustodyHold dependency;
  late Set<String> checkedWallets;
  late Set<String> departingWallets;

  setUp(() async {
    fixture = await ViewFixture.create();
    authority = SessionAuthority();
    dependency = CustodyHold.none;
    checkedWallets = {};
    departingWallets = {};
    inventory = ok(
      await SecretsInventory.open(
        file: fixture.file,
        admission: fixture.admission,
        backupVerification: ViewProofs(),
        authority: authority,
        viewWalletDependencies: (wallets, departing) async {
          checkedWallets = wallets;
          departingWallets = departing;
          return dependency;
        },
      ),
    );
    secrets = Secrets(
      scratchDirectory: () async => fixture.directory.path,
      authority: authority,
    );
    await inventory.lock();
    opened = present(ok(await inventory.authenticate('')).views);
    seed = ok(await secrets.import(words: words, language: Language.english))
        .id;
    mine = viewWallet('mine', signer: 'local', fingerprint: seed.hex);
    ok(
      await inventory.registerWallet(
        mine,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    ok(
      await inventory.registerWallet(
        watch,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  Future<void> use(ViewId view) async =>
      ok(await opened.activate(view, session: present(authority.current)));

  Future<List<String>> listed() async => [
    for (final wallet in ok(await inventory.listWallets())) wallet.id,
  ];

  Future<RegisteredWallet> shown(String id) async => present(
    ok<RegisteredWallet?, SecretFailure>(await inventory.findWallet(id)),
  );

  test('two views keep their own label, birthday and default flag for one '
      'wallet', () async {
    final work = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Work', secrets: {seed}, publicWallets: {watch.id}),
    );
    ok(
      await inventory.setWalletProperties(
        id: mine.id,
        label: 'Savings',
        birthday: DateTime.utc(2020),
        isDefault: true,
      ),
    );
    await use(work.id);
    final copied = await shown(mine.id);
    expect(copied.label, 'label-mine', reason: 'copied when the view was made');
    expect(copied.isDefault, isFalse);
    ok(
      await inventory.setWalletProperties(
        id: mine.id,
        label: 'Decoy',
        birthday: null,
        isDefault: false,
      ),
    );
    expect((await shown(mine.id)).label, 'Decoy');
    expect((await shown(mine.id)).birthday, isNull);

    await use(const ViewId('all'));
    final kept = await shown(mine.id);
    expect(kept.label, 'Savings');
    expect(kept.birthday, DateTime.utc(2020).toIso8601String());
    expect(kept.isDefault, isTrue);
    final selection = ok(
      await inventory.walletsForNetwork(BitcoinNetwork.testnet),
    );
    expect(selection.defaults.map((wallet) => wallet.id), [mine.id]);
  });

  test('a new view lists only the wallets it was given; a later wallet of '
      'the same seed stays out of it', () async {
    final work = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Work', secrets: {seed}),
    );
    final sibling = viewWallet(
      'sibling',
      signer: 'local',
      fingerprint: seed.hex,
      network: 'bitcoinMainnet',
    );
    ok(
      await inventory.registerWallet(
        sibling,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    expect(await listed(), containsAll([mine.id, sibling.id, watch.id]));

    await use(work.id);
    expect(await listed(), [mine.id]);
    expect(ok(await inventory.findWallet(sibling.id)), isNull);
    expect(ok(await inventory.findWallet(watch.id)), isNull);
  });

  test('a watch-only wallet is listed through its membership alone and its '
      'shared row goes with the last view', () async {
    final work = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Work', publicWallets: {watch.id}),
    );
    ok(
      await inventory.removeWallet(
        watch.id,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    expect(await listed(), [mine.id]);
    await use(work.id);
    expect(await listed(), [watch.id]);
    ok(
      await inventory.removeWallet(
        watch.id,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    expect(await listed(), isEmpty);

    // No view lists it any more: registering it is a first registration.
    final renamed = RegisteredWallet(
      id: watch.id,
      secretFingerprint: null,
      masterFingerprint: watch.masterFingerprint,
      signer: watch.signer,
      network: watch.network,
      xpub: watch.xpub,
      externalDescriptor: watch.externalDescriptor,
      internalDescriptor: watch.internalDescriptor,
      label: 'fresh',
      birthday: null,
      isDefault: false,
    );
    ok(
      await inventory.registerWallet(
        renamed,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    expect((await shown(watch.id)).label, 'fresh');
  });

  test('a view can only give the watch-only wallets it lists', () async {
    final refused = await opened
        .administration(present(inventory.foregroundSession.capture()))
        .create(name: 'Work', publicWallets: {mine.id});
    expect((refused as Err).failure, isA<SecretNotFoundFailure>());
    expect(
      (await opened
                  .administration(
                    present(inventory.foregroundSession.capture()),
                  )
                  .create(name: 'Work', publicWallets: {'ghost'})
              as Err)
          .failure,
      isA<SecretNotFoundFailure>(),
    );
    expect(opened.views.map((view) => view.name), ['All']);
  });

  test('attaching a seed lists its wallets with the source properties and '
      'keeps what the target already has', () async {
    final sibling = viewWallet(
      'sibling',
      signer: 'local',
      fingerprint: seed.hex,
      network: 'bitcoinMainnet',
    );
    ok(
      await inventory.registerWallet(
        sibling,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    ok(
      await inventory.setWalletProperties(
        id: mine.id,
        label: 'Main',
        birthday: null,
        isDefault: true,
      ),
    );
    final work = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Work', publicWallets: {}),
    );
    // The target already has a default on the network and its own sibling.
    await use(work.id);
    final other = viewWallet('other', network: 'bitcoinTestnet');
    ok(
      await inventory.registerWallet(
        RegisteredWallet(
          id: other.id,
          secretFingerprint: null,
          masterFingerprint: other.masterFingerprint,
          signer: other.signer,
          network: other.network,
          xpub: other.xpub,
          externalDescriptor: other.externalDescriptor,
          internalDescriptor: other.internalDescriptor,
          label: 'Theirs',
          birthday: null,
          isDefault: true,
        ),
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    await use(const ViewId('all'));
    ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .attach(seed, to: work.id),
    );

    await use(work.id);
    expect(await listed(), [mine.id, other.id, sibling.id]..sort());
    final attached = await shown(mine.id);
    expect(attached.label, 'Main');
    expect(
      attached.isDefault,
      isFalse,
      reason: 'the target keeps its own default on that network',
    );
    expect((await shown(other.id)).isDefault, isTrue);

    // Attaching again keeps the target's own changes.
    ok(
      await inventory.setWalletProperties(
        id: mine.id,
        label: 'Mine here',
        birthday: null,
        isDefault: false,
      ),
    );
    await use(const ViewId('all'));
    ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .attach(seed, to: work.id),
    );
    await use(work.id);
    expect((await shown(mine.id)).label, 'Mine here');
  });

  test('refusing seed detach preserves every membership', () async {
    final sibling = viewWallet(
      'second',
      signer: 'local',
      fingerprint: seed.hex,
    );
    ok(
      await inventory.registerWallet(
        sibling,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    final session = present(inventory.foregroundSession.capture());
    final admin = opened.administration(session);
    final before = await listed();

    dependency = CustodyHold.held;
    final refused = await admin.detach(seed);
    expect(refused, isA<Err<void, SecretFailure>>());
    expect((refused as Err).failure, isA<SecretInUseFailure>());
    expect(checkedWallets, {mine.id, sibling.id, watch.id});
    expect(departingWallets, {mine.id, sibling.id});
    expect(await listed(), before);
    expect(ok(await inventory.referencedFingerprints()), contains(seed));
    expect(ok(await inventory.pendingDeletions()), isEmpty);

    dependency = CustodyHold.none;
    ok(
      await inventory.setWalletProperties(
        id: sibling.id,
        label: null,
        birthday: null,
        isDefault: true,
      ),
    );
    final defaultRefusal = await admin.detach(seed);
    expect((defaultRefusal as Err).failure, isA<SecretInUseFailure>());
    expect(await listed(), before);
    expect(ok(await inventory.referencedFingerprints()), contains(seed));
    expect(ok(await inventory.pendingDeletions()), isEmpty);
  });

  test('detaching a seed takes its wallets out of that view only', () async {
    final work = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Work', secrets: {seed}),
    );
    await use(work.id);
    ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .detach(seed),
    );
    expect(await listed(), isEmpty);
    expect(ok(await inventory.referencedFingerprints()), isEmpty);
    await use(const ViewId('all'));
    expect(await listed(), [mine.id, watch.id]..sort());
  });

  test(
    'deleting a view checks only its own wallets and keeps it on refusal',
    () async {
      final work = ok(
        await opened
            .administration(present(inventory.foregroundSession.capture()))
            .create(name: 'Work', publicWallets: {watch.id}),
      );
      for (final hold in [CustodyHold.held, CustodyHold.unknown]) {
        dependency = hold;
        expect(
          await opened
              .administration(present(inventory.foregroundSession.capture()))
              .delete(work.id),
          isA<Err>(),
        );
        expect(checkedWallets, {watch.id});
        expect(opened.views.map((view) => view.id), contains(work.id));
      }
      dependency = CustodyHold.none;
      ok(
        await opened
            .administration(present(inventory.foregroundSession.capture()))
            .delete(work.id),
      );
      expect(await listed(), [mine.id, watch.id]..sort());
    },
  );

  test('deleting a view with its own default wallet is refused', () async {
    final work = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Work', publicWallets: {watch.id}),
    );
    await use(work.id);
    ok(
      await inventory.setWalletProperties(
        id: watch.id,
        label: null,
        birthday: null,
        isDefault: true,
      ),
    );
    await use(const ViewId('all'));
    final result = await opened
        .administration(present(inventory.foregroundSession.capture()))
        .delete(work.id);
    expect((result as Err).failure, isA<SecretInUseFailure>());
    expect(checkedWallets, isEmpty);
    await use(work.id);
    expect(await listed(), [watch.id]);
  });

  test('deleting a view drops the watch-only rows only it listed', () async {
    final shared = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Shared', publicWallets: {watch.id}),
    );
    final alone = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Alone'),
    );
    await use(alone.id);
    final own = viewWallet('own');
    ok(
      await inventory.registerWallet(
        own,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    await use(const ViewId('all'));
    ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .delete(alone.id),
    );
    ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .delete(shared.id),
    );
    expect(await listed(), [mine.id, watch.id]..sort());

    // Nothing lists `own` any more, so it registers afresh in this view.
    ok(
      await inventory.registerWallet(
        own,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    expect(await listed(), contains(own.id));
  });

  group('registering a wallet another view may list', () {
    late ViewId work;

    setUp(() async {
      work = ok(
        await opened
            .administration(present(inventory.foregroundSession.capture()))
            .create(name: 'Work'),
      ).id;
      await use(work);
    });

    test('a watch-only wallet is listed with the registration properties, '
        'whether or not another view lists it', () async {
      final unlisted = viewWallet('unlisted');
      for (final wallet in [watch, unlisted]) {
        ok(
          await inventory.registerWallet(
            RegisteredWallet(
              id: wallet.id,
              secretFingerprint: null,
              masterFingerprint: wallet.masterFingerprint,
              signer: wallet.signer,
              network: wallet.network,
              xpub: wallet.xpub,
              externalDescriptor: '${wallet.externalDescriptor}#checksum',
              internalDescriptor: wallet.internalDescriptor,
              label: 'Here',
              birthday: null,
              isDefault: false,
            ),
            session: present(inventory.foregroundSession.capture()),
          ),
        );
        expect((await shown(wallet.id)).label, 'Here');
        expect(
          (await inventory.registerWallet(
            wallet,
            session: present(inventory.foregroundSession.capture()),
          ) as Err).failure,
          isA<WalletAlreadyRegisteredFailure>(),
          reason: 'only a wallet this view lists is already registered',
        );
      }
      await use(const ViewId('all'));
      expect((await shown(watch.id)).label, 'label-watch');
    });

    test('another wallet under a listed identifier is the duplicate, never '
        'an overwrite', () async {
      final forged = RegisteredWallet(
        id: watch.id,
        secretFingerprint: null,
        masterFingerprint: watch.masterFingerprint,
        signer: watch.signer,
        network: watch.network,
        xpub: watch.xpub,
        externalDescriptor: 'wpkh(other-key/0/*)',
        internalDescriptor: watch.internalDescriptor,
        label: 'Forged',
        birthday: null,
        isDefault: false,
      );
      expect(
        (await inventory.registerWallet(
          forged,
          session: present(inventory.foregroundSession.capture()),
        ) as Err).failure,
        isA<WalletAlreadyRegisteredFailure>(),
      );
      expect(await listed(), isEmpty);
      await use(const ViewId('all'));
      expect(
        (await shown(watch.id)).externalDescriptor,
        watch.externalDescriptor,
      );
    });

    test('a seed this view does not hold is not found without the words, '
        'whoever else holds it', () async {
      final unheld = viewWallet(
        'unheld',
        signer: 'local',
        fingerprint: 'bbbbbbbb',
      );
      for (final wallet in [mine, unheld]) {
        expect(
          (await inventory.registerWallet(
            wallet,
            session: present(inventory.foregroundSession.capture()),
          ) as Err).failure,
          isA<SecretNotFoundFailure>(),
        );
      }
      expect(await listed(), isEmpty);
      expect(ok(await inventory.referencedFingerprints()), isEmpty);
    });

    test('a seed another view already holds keeps its backup evidence when '
        'its words are imported here', () async {
      ok(await secrets.find(words: words, language: Language.english));
      final preserved = <bool>[];
      ok(
        await inventory.registerWallet(
          mine,
          prepareProperties: (existing) async {
            preserved.add(existing);
            return const Ok(null);
          },
          session: present(inventory.foregroundSession.capture()),
        ),
      );
      expect(preserved, [
        true,
      ], reason: 'never downgrade the proof a shared seed already has');
    });

    test('with the words proved, the wallet of another view is listed here '
        'with the registration properties', () async {
      expect(
        ok(await secrets.find(words: words, language: Language.english))?.id,
        seed,
      );
      ok(
        await inventory.registerWallet(
          mine,
          session: present(inventory.foregroundSession.capture()),
        ),
      );
      expect(await listed(), [mine.id]);
      expect(ok(await inventory.referencedFingerprints()), [seed]);
      ok(
        await inventory.setWalletProperties(
          id: mine.id,
          label: 'Work label',
          birthday: null,
          isDefault: false,
        ),
      );
      await use(const ViewId('all'));
      expect((await shown(mine.id)).label, 'label-mine');
    });
  });

  test('removing a wallet another view lists succeeds and leaves that '
      'view its listing', () async {
    final work = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Work', secrets: {seed}),
    );
    ok(
      await inventory.removeWallet(
        mine.id,
        session: present(inventory.foregroundSession.capture()),
      ),
    );
    expect(ok(await inventory.findWallet(mine.id)), isNull);
    expect(
      ok(await inventory.referencedFingerprints()),
      isEmpty,
      reason: 'the seed membership stays, the listed wallet is gone',
    );
    await use(work.id);
    expect((await shown(mine.id)).label, 'label-mine');
  });
}
