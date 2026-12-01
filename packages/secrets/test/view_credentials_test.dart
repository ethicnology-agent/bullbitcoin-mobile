// Each test derives Argon2id once per credential row for every entry and
// proposal; under load that exceeds the default 30 seconds.
@Timeout(Duration(minutes: 3))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/src/crypto/access_verifier.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

void main() => multiViewSuite(_suite);

final class _Proofs implements InventoryBackupVerification {
  final Set<String> verified = {};

  @override
  Future<Result<BackupProof, SecretFailure>> verify(
    Fingerprint secret, {
    ({String walletId, bool regtest})? replacingWallet,
  }) async => Ok(
    verified.contains(secret.hex) ? BackupProof.verified : BackupProof.missing,
  );
}

void _suite() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;
  late SessionAuthority authority;
  late SecretsInventory inventory;
  late _Proofs proofs;

  /// The PIN of the view in use, which a PIN-sensitive command proves.
  String? activePin;

  setUp(() async {
    fixture = await ViewFixture.create();
    authority = SessionAuthority();
    proofs = _Proofs();
    activePin = null;
    inventory = ok(
      await SecretsInventory.open(
        file: fixture.file,
        admission: fixture.admission,
        authority: authority,
        backupVerification: proofs,
      ),
    );
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  ViewAdministration administration() =>
      present(inventory.openedViews).administration;

  Future<Result<ViewSummary, SecretFailure>> attempt(
    String name,
    ViewProtection protection, {
    String? currentPin,
  }) => administration().create(
    name: name,
    protection: protection,
    currentPin: currentPin ?? activePin,
  );

  Future<ViewSummary> create(String name, ViewProtection protection) async =>
      ok(await attempt(name, protection));

  /// Changes the PIN of the view in use, proving the current one.
  Future<void> rotate(String pin) async {
    ok(await inventory.setCredential(pin, currentPin: activePin));
    activePin = pin;
  }

  Future<List<String>> names(String pin) async {
    final result = ok(await inventory.authenticate(pin));
    expect(result.attempt.accepted, isTrue, reason: pin);
    activePin = pin;
    return present(result.views).views.map((v) => v.name).toList();
  }

  Future<String> credentialOf(String view) async =>
      present((await fixture.credentials())[view]).id;

  Future<({int attempts, int? until})> counter(String view) async {
    final row = present((await fixture.credentials())[view]);
    return (attempts: row.attempts, until: row.until);
  }

  group('atomic protection', () {
    late Secrets secrets;
    late Fingerprint seed;

    setUp(() async {
      secrets = Secrets(
        scratchDirectory: () async => fixture.directory.path,
        authority: authority,
      );
      seed = ok(await secrets.generate()).id;
      ok(
        await inventory.registerWallet(
          viewWallet('mine', signer: 'local', fingerprint: seed.hex),
        ),
      );
      await create('Work', const ViewProtection.inherit());
    });

    Future<void> nothingProtected({required int views}) async {
      expect(await fixture.viewRows(), views);
      expect(await fixture.credentialRows(), 0);
      expect(ok(await inventory.isProtected()), isFalse);
    }

    test('the preflight judges only seeds of the view in use', () async {
      final work = present(inventory.openedViews).views
          .singleWhere((v) => v.name == 'Work');
      ok(await present(inventory.openedViews).activate(work.id));
      final refused = await administration().unbackedFor(
        secrets: {seed},
        withPin: true,
      );
      expect(
        (refused as Err).failure,
        isA<SecretNotFoundFailure>(),
        reason: 'a seed of another view is reported as absent',
      );
    });

    test('the preflight names every seed a first PIN would protect, and none '
        'without a PIN', () async {
      expect(ok(await administration().unbackedFor(withPin: true)), [seed]);
      expect(ok(await administration().unbackedFor(withPin: false)), isEmpty);
      expect(ok(await inventory.unbackedSecrets()), [seed]);
      proofs.verified.add(seed.hex);
      expect(ok(await administration().unbackedFor(withPin: true)), isEmpty);
    });

    test('a first PIN is refused by a seed of another view and changes '
        'nothing', () async {
      final work = present(inventory.openedViews).views
          .singleWhere((v) => v.name == 'Work');
      ok(await present(inventory.openedViews).activate(work.id));
      final refused = await inventory.setCredential('1111');
      expect((refused as Err).failure, isA<BackupRequiredFailure>());
      await nothingProtected(views: 2);
      proofs.verified.add(seed.hex);
      await rotate('1111');
      expect(
        (await fixture.credentials()).keys,
        unorderedEquals(['all', work.id.value]),
      );
    });

    test(
      'creating with a PIN for every view protects them all at once',
      () async {
        proofs.verified.add(seed.hex);
        final every = await create(
          'Every',
          const ViewProtection.everyView('1111'),
        );
        expect(every.isProtected, isTrue);
        final credentials = await fixture.credentials();
        expect(credentials, hasLength(3));
        expect(credentials.values.map((c) => c.id).toSet(), hasLength(1));
        expect(
          present(inventory.openedViews).views.every((v) => v.isProtected),
          isTrue,
        );
      },
    );

    test('a backup refusal rolls the creation back entirely', () async {
      for (final protection in const [
        ViewProtection.everyView('1111'),
        ViewProtection.split(everyView: '1111', own: '2222'),
      ]) {
        final refused = await attempt('Late', protection);
        expect((refused as Err).failure, isA<BackupRequiredFailure>());
        await nothingProtected(views: 2);
      }
      expect(present(inventory.openedViews).views, hasLength(2));
    });

    test(
      'a failure on the last write rolls the creation back entirely',
      () async {
        proofs.verified.add(seed.hex);
        await fixture.sqlWhileOpen(inventory, [
          'CREATE TRIGGER injected AFTER UPDATE OF background_enabled ON views '
              "BEGIN SELECT RAISE(ABORT, 'injected'); END",
        ]);
        final failed = await attempt(
          'Late',
          const ViewProtection.split(everyView: '1111', own: '2222'),
        );
        expect((failed as Err).failure, isA<StoreSecretFailure>());
        await nothingProtected(views: 2);
        expect(present(inventory.openedViews).views, hasLength(2));
      },
    );

    test('a protection that does not fit the installation is refused before '
        'anything is written', () async {
      final own = await attempt('Own', const ViewProtection.own('2222'));
      expect((own as Err).failure, isA<ViewProtectionConflictFailure>());
      await nothingProtected(views: 2);
      proofs.verified.add(seed.hex);
      await rotate('1111');
      final every = await attempt('All', const ViewProtection.everyView('3'));
      expect((every as Err).failure, isA<ViewProtectionConflictFailure>());
      expect(await fixture.viewRows(), 2);
      expect(await fixture.credentialRows(), 1);
    });

    test('a split gives the existing views one PIN and the new view its own, '
        'background off', () async {
      proofs.verified.add(seed.hex);
      final decoy = await create(
        'Decoy',
        const ViewProtection.split(everyView: '1111', own: '2222'),
      );
      expect(decoy.backgroundEnabled, isFalse);
      await inventory.lock();
      expect(await names('1111'), ['All', 'Work']);
      await inventory.lock();
      expect(await names('2222'), ['Decoy']);
    });
  });

  group('proposals', () {
    setUp(() async {
      await rotate('1111');
      await create('Decoy', const ViewProtection.own('2222'));
      await inventory.lock();
      expect(await names('2222'), ['Decoy']);
    });

    test('a PIN matching a credential the session did not open joins it '
        'without opening its views', () async {
      final joined = await create('Hidden', const ViewProtection.own('1111'));
      expect(await fixture.credentialRows(), 2, reason: 'no new row');
      expect(await credentialOf(joined.id.value), await credentialOf('all'));
      expect(present(inventory.openedViews).views.map((v) => v.name), [
        'Decoy',
        'Hidden',
      ]);
      await inventory.lock();
      expect(await names('1111'), ['All', 'Hidden']);
    });

    test('a PIN matching nothing counts as a wrong entry for every credential '
        'the session did not open', () async {
      await create('Other', const ViewProtection.own('9999'));
      expect((await counter('all')).attempts, 1);
      expect(await fixture.credentialRows(), 3);
    });

    test('a match and a non-match cost the same derivations', () async {
      var derived = AccessVerifier.derivations;
      await create('Match', const ViewProtection.own('1111'));
      final match = AccessVerifier.derivations - derived;
      derived = AccessVerifier.derivations;
      await create('Miss', const ViewProtection.own('9998'));
      final miss = AccessVerifier.derivations - derived;
      expect(match, miss);
      expect(
        match,
        5,
        reason:
            'the current PIN against both credentials, a fresh verifier '
            'and both credentials',
      );
    });

    test('a PIN of its own needs the current PIN first: a wrong one counts '
        'like an unlock entry and no proposal is compared', () async {
      final before = await counter('all');
      final derived = AccessVerifier.derivations;
      final refused = await administration().create(
        name: 'Guess',
        protection: const ViewProtection.own('1111'),
        currentPin: '0000',
      );
      expect((refused as Err).failure, isA<AccessRefusedFailure>());
      expect(
        AccessVerifier.derivations - derived,
        2,
        reason: 'every credential, as an unlock, and no proposal',
      );
      expect(
        (await counter('all')).attempts,
        before.attempts + 1,
        reason: 'a miss charges every credential compared',
      );
      final decoy = present(inventory.openedViews).views.single.id.value;
      expect((await counter(decoy)).attempts, 1);
      expect(await fixture.viewRows(), 2);
      final setPin = await administration().setPin(
        present(inventory.openedViews).views.single.id,
        '1111',
        currentPin: '0000',
      );
      expect((setPin as Err).failure, isA<AccessRefusedFailure>());
      expect((await counter(decoy)).attempts, 2);
      expect((await counter('all')).attempts, before.attempts + 2);
      expect(await fixture.credentialRows(), 2);
    });

    test(
      'during a cooldown of the view in use, proposals are refused',
      () async {
        final decoy = present(inventory.openedViews).views.single.id.value;
        await fixture.cool(decoy);
        final refused = await attempt(
          'Guess',
          const ViewProtection.own('1111'),
        );
        final failure = (refused as Err).failure;
        expect(failure, isA<AccessRefusedFailure>());
        expect((await counter(decoy)).attempts, 4);
        expect(await fixture.viewRows(), 2);
        expect(
          (failure as AccessRefusedFailure).remaining,
          ok(await inventory.accessStatus()).remaining,
          reason: 'the installation-wide value, not the view\'s own cooldown',
        );
      },
    );

    test('a current PIN matching another credential leaves the same state '
        'and answer as a total miss', () async {
      final decoy = present(inventory.openedViews).views.single.id.value;
      final mine = await credentialOf(decoy);
      final all = await credentialOf('all');
      await fixture.sqlWhileOpen(inventory, [
        'INSERT INTO credential_skips (credential_id, skipped_id) '
            "VALUES ('$all', '$mine')",
      ]);
      Future<
        ({Object? remaining, Object counters, Object skips, Object status})
      >
      enter(String pin) async {
        final refused = await attempt(
          'Guess',
          ViewProtection.own('7777'),
          currentPin: pin,
        );
        final failure = (refused as Err).failure as AccessRefusedFailure;
        return (
          remaining: failure.remaining,
          counters: await fixture.credentials(),
          skips: await fixture.skips(),
          status: ok(await inventory.accessStatus()).remaining,
        );
      }

      final miss = await enter('0000');
      expect(miss.counters, {
        'all': (id: all, attempts: 1, until: null as int?),
        decoy: (id: mine, attempts: 1, until: null as int?),
      });
      expect(miss.skips, {(all, mine)});
      final other = await enter('1111');
      expect(other.counters, {
        'all': (id: all, attempts: 2, until: null as int?),
        decoy: (id: mine, attempts: 2, until: null as int?),
      }, reason: 'charged like the miss, nothing forgiven');
      expect(other.skips, {(all, mine)}, reason: 'nothing settled');
      expect(other.remaining, miss.remaining);
      expect(other.status, miss.status);
      expect(other.remaining, other.status);
    });

    test('a joined credential stays unopened: a later proposal is charged '
        'against it', () async {
      await create('Hidden', const ViewProtection.own('1111'));
      await create('Other', const ViewProtection.own('7777'));
      expect((await counter('all')).attempts, 1);
    });

    test('changing the PIN of a view that joined an unopened credential moves '
        'that view alone', () async {
      final hidden = await create('Hidden', const ViewProtection.own('1111'));
      ok(await present(inventory.openedViews).activate(hidden.id));
      activePin = '1111';
      await rotate('3333');
      await inventory.lock();
      expect(await names('1111'), ['All'], reason: 'the owner keeps the PIN');
      await inventory.lock();
      expect(await names('3333'), ['Hidden']);
    });

    test('a PIN equal to an opened credential\'s joins it at once, with no '
        'charge to it and the same derivations', () async {
      final decoy = await credentialOf(
        present(inventory.openedViews).views.single.id.value,
      );
      final before = await counter('all');
      final derived = AccessVerifier.derivations;
      final twin = await create('Twin', const ViewProtection.own('2222'));
      expect(AccessVerifier.derivations - derived, 5);
      expect(await credentialOf(twin.id.value), decoy);
      expect(await fixture.credentialRows(), 2);
      expect(
        (await counter('all')).attempts,
        before.attempts,
        reason: 'like an unlock, a match charges no other credential',
      );
    });

    test('changing the PIN right after a PIN joined an opened credential '
        'leaves the old PIN opening nothing', () async {
      await create('Twin', const ViewProtection.own('2222'));
      await rotate('4444');
      await inventory.lock();
      expect(ok(await inventory.authenticate('2222')).views, isNull);
      expect(await names('4444'), ['Decoy', 'Twin']);
    });

    test('changing the PIN moves the same views whether the credential was '
        'joined or written by the session', () async {
      for (final pin in ['1111', '9999']) {
        await inventory.lock();
        expect(await names('2222'), contains('Decoy'));
        final first = await create('First $pin', ViewProtection.own(pin));
        ok(await present(inventory.openedViews).activate(first.id));
        activePin = pin;
        await create('Sibling $pin', const ViewProtection.inherit());
        await rotate('5$pin');
        await inventory.lock();
        expect(await names('5$pin'), ['First $pin', 'Sibling $pin']);
      }
      await inventory.lock();
      expect(await names('1111'), ['All'], reason: 'not opened, not moved');
    });

    test('a change of PIN that joins another credential drops what the old '
        'PIN owed', () async {
      final decoy = present(inventory.openedViews).views.single.id.value;
      final mine = await credentialOf(decoy);
      final all = await credentialOf('all');
      // A credential with another PIN that the decoy's still owes a
      // comparison: the merge must not carry that debt onto the joined row.
      await fixture.sqlWhileOpen(inventory, [
        'INSERT INTO credentials (id, scheme, salt, params, verifier) '
            "SELECT 'credential-other', scheme, salt, params, verifier "
            "FROM credentials WHERE id = '$mine'",
        'INSERT INTO views (id, name, background_enabled, credential_id) '
            "VALUES ('o', 'Other', 0, 'credential-other')",
        'INSERT INTO credential_skips (credential_id, skipped_id) '
            "VALUES ('$mine', 'credential-other')",
      ]);
      await rotate('1111');
      expect(await credentialOf(decoy), all);
      expect(await fixture.skips(), isEmpty);
    });

    test('changing the PIN to another opened credential\'s joins it', () async {
      await inventory.lock();
      expect(await names('1111'), ['All']);
      expect(
        present(ok(await inventory.authenticate('2222')).views).views
            .map((v) => v.name),
        ['All', 'Decoy'],
      );
      ok(await present(inventory.openedViews).activate(const ViewId('all')));
      await rotate('2222');
      expect(await fixture.credentialRows(), 1);
      await inventory.lock();
      expect(ok(await inventory.authenticate('1111')).views, isNull);
      expect(await names('2222'), ['All', 'Decoy']);
    });

    test(
      'a listing recorded while a credential cools survives a merge',
      () async {
        await fixture.cool('all');
        final guess = await create('Guess', const ViewProtection.own('8888'));
        final listed = await credentialOf(guess.id.value);
        final all = await credentialOf('all');
        expect(await fixture.skips(), {(listed, all)});
        await rotate('8888');
        final decoy = present(inventory.openedViews).views
            .singleWhere((v) => v.name == 'Decoy')
            .id
            .value;
        expect(await credentialOf(decoy), listed, reason: 'merged into it');
        expect(await fixture.skips(), {(listed, all)});
        expect((await counter('all')).attempts, 4, reason: 'still cooling');
      },
    );

    test('a different PIN for a view on a joined credential moves that view '
        'alone', () async {
      final hidden = await create('Hidden', const ViewProtection.own('1111'));
      ok(
        await administration().setPin(
          hidden.id,
          '6666',
          currentPin: present(activePin),
        ),
      );
      await inventory.lock();
      expect(await names('1111'), ['All']);
      await inventory.lock();
      expect(await names('6666'), ['Hidden']);
    });

    test('a different PIN for an opened view is a proposal too', () async {
      final decoy = present(inventory.openedViews).views.single;
      ok(
        await administration().setPin(
          decoy.id,
          '1111',
          currentPin: present(activePin),
        ),
      );
      expect(await fixture.credentialRows(), 1, reason: 'joined, the old went');
      expect(present(inventory.openedViews).views.map((v) => v.name), [
        'Decoy',
      ]);
    });

    test('a credential in its cooldown never delays a proposal: it is skipped, '
        'listed and left as it was', () async {
      await fixture.cool('all');
      final before = await counter('all');
      final written = await create('Guess', const ViewProtection.own('1111'));
      expect(await counter('all'), before);
      final guess = await credentialOf(written.id.value);
      expect(guess, isNot(await credentialOf('all')), reason: 'not compared');
      expect(await fixture.skips(), {(guess, await credentialOf('all'))});
    });

    test('guesses proposed during a cooldown are charged at the first unlock '
        'that matches them, once', () async {
      await fixture.cool('all');
      final right = await create('Right', const ViewProtection.own('1111'));
      await create('Wrong', const ViewProtection.own('5555'));
      await inventory.lock();
      await fixture.warm('all');
      expect(await names('5555'), ['Wrong']);
      expect(
        (await counter('all')).attempts,
        4,
        reason: 'the comparison it skipped is owed, and charged',
      );
      await inventory.lock();
      expect(await names('5555'), ['Wrong']);
      expect((await counter('all')).attempts, 4, reason: 'charged once');
      expect(await fixture.skips(), {
        (await credentialOf(right.id.value), await credentialOf('all')),
      }, reason: 'the owed comparison of an unmatched row stays owed');
    });

    test('an owed comparison that matches is removed without a charge, and '
        'duplicate credentials merge with the union of their views', () async {
      await fixture.cool('all');
      final right = await create('Right', const ViewProtection.own('1111'));
      await inventory.lock();
      await fixture.warm('all');
      expect(await names('1111'), ['All', 'Right']);
      expect(await credentialOf(right.id.value), await credentialOf('all'));
      expect((await counter('all')).attempts, 0, reason: 'C1: no charge');
      expect(await fixture.credentialRows(), 2, reason: 'merged');
      expect(await fixture.skips(), isEmpty);
    });

    test(
      'a credential listed by several matching rows is charged once',
      () async {
        await fixture.cool('all');
        final first = await create('First', const ViewProtection.own('5555'));
        await inventory.lock();
        expect(await names('5555'), ['First']);
        await fixture.cool(first.id.value);
        // The first row is cooling and not opened here, so a second row with
        // the same PIN is written and lists both.
        await inventory.lock();
        expect(await names('2222'), ['Decoy']);
        final second = await create('Second', const ViewProtection.own('5555'));
        expect(
          await credentialOf(second.id.value),
          isNot(await credentialOf(first.id.value)),
        );
        await inventory.lock();
        await fixture.warm('all');
        await fixture.warm(first.id.value);
        final allBefore = (await counter('all')).attempts;
        expect(await names('5555'), ['First', 'Second']);
        expect((await counter('all')).attempts, allBefore + 1, reason: 'C2');
        expect(
          await credentialOf(first.id.value),
          await credentialOf(second.id.value),
          reason: 'A1: merged',
        );
        expect(await fixture.skips(), isEmpty, reason: 'C1 and the charge');
      },
    );

    test(
      'a merge keeps the union of memberships and of owed comparisons',
      () async {
        await inventory.lock();
        final all = await credentialOf('all');
        final decoy = (await fixture.credentials()).values
            .singleWhere((c) => c.id != all)
            .id;
        // A second row with the decoy PIN, sorting after every generated id so
        // it is the one merged away, holding a view and an owed comparison.
        await fixture.sqlWhileOpen(inventory, [
          'INSERT INTO credentials (id, scheme, salt, params, verifier) '
              "SELECT 'credential-zz', scheme, salt, params, verifier "
              "FROM credentials WHERE id = '$decoy'",
          'INSERT INTO views (id, name, background_enabled, credential_id) '
              "VALUES ('dup', 'Duplicate', 0, 'credential-zz')",
          'INSERT INTO credential_skips (credential_id, skipped_id) '
              "VALUES ('credential-zz', '$all')",
        ]);
        await fixture.cool('all');
        expect(await names('2222'), ['Decoy', 'Duplicate']);
        expect(await fixture.credentialRows(), 2);
        expect(await credentialOf('dup'), decoy, reason: 'memberships moved');
        expect(await fixture.skips(), {(decoy, all)}, reason: 'skips kept');
      },
    );

    test('an interrupted merge leaves both credentials as they were', () async {
      await fixture.cool('all');
      final right = await create('Right', const ViewProtection.own('1111'));
      await inventory.lock();
      await fixture.warm('all');
      await fixture.sqlWhileOpen(inventory, [
        'CREATE TRIGGER injected BEFORE DELETE ON credentials '
            "BEGIN SELECT RAISE(ABORT, 'injected'); END",
      ]);
      final before = await fixture.credentials();
      final skips = await fixture.skips();
      expect(await inventory.authenticate('1111'), isA<Err>());
      expect(await fixture.credentials(), before);
      expect(await fixture.skips(), skips);
      expect(
        await credentialOf(right.id.value),
        isNot(await credentialOf('all')),
      );
    });
  });
}
