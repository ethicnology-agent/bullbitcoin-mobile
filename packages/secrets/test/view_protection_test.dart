import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart'
    show
        BackupRequiredFailure,
        PinCooldownFailure,
        PinRejectedFailure,
        StoreSecretFailure;
import 'package:secrets/src/crypto/access_verifier.dart';
import 'package:secrets/storage.dart';

import 'attempt_counter_test.dart' show expectedSequence, missesUnlockMiss;
import 'support/view_fixture.dart';

void main() => multiViewSuite(_suite);

/// Protection is all or none: no PIN anywhere, or a PIN on every view.
void _suite() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;
  late SessionAuthority authority;
  late ViewProofs proofs;
  late SecretsInventory inventory;

  Future<SecretsInventory> open() async => ok(
    await SecretsInventory.open(
      file: fixture.file,
      admission: fixture.admission,
      backupVerification: proofs,
      authority: authority,
    ),
  );

  setUp(() async {
    fixture = await ViewFixture.create();
    await fixture.sql([
      "INSERT INTO views (id, name, background_enabled) VALUES ('b', 'Bravo', 1)",
      "INSERT INTO views (id, name, background_enabled) VALUES ('c', 'Charlie', 1)",
    ]);
    authority = SessionAuthority();
    proofs = ViewProofs();
    inventory = await open();
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  List<String> names(OpenedViews views) => [
    for (final view in views.views) view.name,
  ];

  group('the first PIN', () {
    test('protects every view at once', () async {
      ok(await inventory.setCredential('582039'));
      expect(
        present(inventory.openedViews).views.every((v) => v.isProtected),
        isTrue,
      );
      await inventory.lock();
      expect(ok(await inventory.authenticate('000000')).views, isNull);
      final opened = ok(await inventory.authenticate('582039'));
      expect(names(present(opened.views)), ['All', 'Bravo', 'Charlie']);
      expect(await fixture.credentialRows(), 1);
    });

    test('proves the seeds of every view, and a missing proof protects '
        'nothing', () async {
      await inventory.insertWalletInViewForTesting(
        view: 'c',
        wallet: viewWallet('cold', fingerprint: 'fedcba98', signer: 'local'),
      );
      proofs.missing.add('fedcba98');
      expect(ok(await inventory.unbackedSecrets()).map((f) => f.hex), [
        'fedcba98',
      ]);
      final refused = await inventory.setCredential('582039');
      expect(
        (refused as Err<void, Failure>).failure,
        isA<BackupRequiredFailure>(),
      );
      expect(ok(await inventory.isProtected()), isFalse);
      expect(await fixture.credentialRows(), 0);
      expect(await fixture.mirageActive(), isFalse);
    });

    test('protects nothing unless it reaches every view', () async {
      // A view row the write cannot change, as an unreadable or locked row
      // would leave it.
      await fixture.sql([
        "CREATE TRIGGER keep_c BEFORE UPDATE ON views WHEN old.id = 'c' "
            'BEGIN SELECT RAISE(IGNORE); END',
      ]);
      final refused = await inventory.setCredential('582039');
      expect(
        (refused as Err<void, Failure>).failure,
        isA<StoreSecretFailure>(),
      );
      expect(ok(await inventory.isProtected()), isFalse);
      expect(await fixture.credentialRows(), 0);
      expect(await fixture.mirageActive(), isFalse);
    });

    test('over two views or more starts Mirage, which stays on', () async {
      expect(await fixture.mirageActive(), isFalse);
      ok(await inventory.setCredential('582039'));
      expect(await fixture.mirageActive(), isTrue);
      ok(await inventory.setCredential('371958'));
      expect(await fixture.mirageActive(), isTrue);
    });
  });

  group('a PIN proposed while a PIN exists', () {
    // All and Bravo share one PIN; Charlie has another, which a session
    // opened by the first never sees.
    setUp(() async {
      await fixture.protect('all', '417263', credential: 'x');
      await fixture.protect('b', '417263', credential: 'x');
      await fixture.protect('c', '630859', credential: 'y');
      await inventory.close();
      inventory = await open();
      final opened = ok(await inventory.authenticate('417263'));
      expect(names(present(opened.views)), ['All', 'Bravo']);
    });

    Future<int> failedAttempts() async =>
        ok(await inventory.accessStatus()).failedAttempts;

    Future<List<String>> unlock(String pin) async {
      await inventory.lock();
      final result = ok(await inventory.authenticate(pin));
      final views = result.views;
      return views == null ? const [] : names(views);
    }

    test('spends one attempt whether or not it matches', () async {
      expect(await failedAttempts(), 0);
      ok(await inventory.setCredential('794126'));
      expect(await failedAttempts(), 1);
      ok(await inventory.setCredential('630859'));
      expect(await failedAttempts(), 2);
    });

    test('waits for the cooldown and then changes nothing', () async {
      final later = DateTime.now()
          .add(const Duration(minutes: 1))
          .millisecondsSinceEpoch;
      await fixture.sql([
        'UPDATE access_state SET failed_attempts = 4, '
            'locked_until = $later, cooldown_ms = NULL WHERE singleton = 1',
      ]);
      final refused = await inventory.setCredential('794126');
      expect(
        (refused as Err<void, Failure>).failure,
        isA<PinCooldownFailure>().having(
          (f) => f.remaining,
          'remaining',
          greaterThan(Duration.zero),
        ),
      );
      expect(await failedAttempts(), 4, reason: 'a refusal spends nothing');
      await fixture.sql([
        'UPDATE access_state SET failed_attempts = 0, locked_until = NULL, '
            'cooldown_ms = 0, cooldown_boot_ms = NULL WHERE singleton = 1',
      ]);
      expect(await unlock('794126'), isEmpty);
      expect(await unlock('417263'), ['All', 'Bravo']);
    });

    test('joins a credential with the same PIN, keeps one row and opens '
        'nothing more until an unlock', () async {
      ok(await inventory.setCredential('630859'));
      expect(await fixture.credentialRows(), 1);
      expect(names(present(inventory.openedViews)), ['All', 'Bravo']);
      expect(await unlock('417263'), isEmpty);
      expect(await unlock('630859'), ['All', 'Bravo', 'Charlie']);
    });

    test('a later change moves only the views this session opened', () async {
      ok(await inventory.setCredential('630859'));
      ok(await inventory.setCredential('258417'));
      expect(await fixture.credentialRows(), 2);
      expect(await unlock('630859'), ['Charlie']);
      expect(await unlock('258417'), ['All', 'Bravo']);
    });

    test('a new PIN moves the opened views that share it, never another '
        "credential's", () async {
      ok(await inventory.setCredential('906341'));
      expect(await unlock('906341'), ['All', 'Bravo']);
      expect(await unlock('630859'), ['Charlie']);
      expect(await fixture.credentialRows(), 2, reason: 'x was retired');
    });
  });

  test('once Mirage is on a PIN can still be changed', () async {
    ok(await inventory.setCredential('582039'));
    expect(await fixture.mirageActive(), isTrue);
    ok(await inventory.setCredential('371958'));
    await inventory.lock();
    expect(ok(await inventory.authenticate('371958')).views, isNotNull);
  });

  test(
    'a cooldown is reported before a missing backup, as for a new view',
    () async {
      await fixture.protect('b', '417263');
      await inventory.insertWalletInViewForTesting(
        view: 'all',
        wallet: viewWallet('hot', fingerprint: 'fedcba98', signer: 'local'),
      );
      proofs.missing.add('fedcba98');
      final later = DateTime.now()
          .add(const Duration(minutes: 1))
          .millisecondsSinceEpoch;
      await fixture.sql([
        'UPDATE access_state SET failed_attempts = 4, '
            'locked_until = $later, cooldown_ms = NULL WHERE singleton = 1',
      ]);
      authority.grant('all');
      final refused = await inventory.setCredential('794126');
      expect(
        (refused as Err<void, Failure>).failure,
        isA<PinCooldownFailure>(),
      );
    },
  );

  test('three misses, an unlock and a miss look the same with two '
      'credentials as with one', () async {
    await fixture.protect('all', '582039', credential: 'x');
    await fixture.protect('b', '582039', credential: 'x');
    await fixture.protect('c', '630859', credential: 'y');
    await inventory.close();
    inventory = await open();
    await inventory.lock();
    expect(await missesUnlockMiss(inventory, pin: '582039'), expectedSequence);
    await inventory.lock();
    expect(
      ok(await inventory.authenticate('630859')).attempt.failedAttempts,
      4,
      reason: 'every credential matching resets nothing either',
    );
  });

  group('the work of a guess does not tell how many PINs exist', () {
    Future<void> layout(int credentials) async {
      await fixture.protect('all', '417263', credential: 'x');
      await fixture.protect(
        'b',
        credentials >= 2 ? '630859' : '417263',
        credential: credentials >= 2 ? 'y' : 'x',
      );
      await fixture.protect(
        'c',
        credentials >= 3 ? '794126' : '417263',
        credential: credentials >= 3 ? 'z' : 'x',
      );
      await inventory.close();
      inventory = await open();
      await inventory.lock();
    }

    Future<int> derivations(Future<void> Function() action) async {
      final before = AccessVerifier.derivations;
      await action();
      return AccessVerifier.derivations - before;
    }

    for (final credentials in [1, 2, 3]) {
      test('$credentials credential(s): every unlock and proposal derives '
          'three verifiers', () async {
        await layout(credentials);
        expect(
          await derivations(
            () async => ok(await inventory.authenticate('000000')),
          ),
          3,
        );
        expect(
          await derivations(
            () async => ok(await inventory.authenticate('417263')),
          ),
          3,
        );
        authority.grant('all');
        expect(
          await derivations(
            () async => ok(await inventory.setCredential('258417')),
          ),
          3,
        );
        await inventory.lock();
        expect(ok(await inventory.authenticate('258417')).views, isNotNull);
      });
    }

    test('at three PINs a new view needs a PIN already in use', () async {
      await layout(3);
      ok(await inventory.authenticate('417263'));
      final refused = await present(inventory.openedViews)
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Work', protection: const ViewProtection.pin('258417'));
      expect((refused as Err).failure, isA<PinRejectedFailure>());
      expect(await fixture.credentialRows(), 3);
      expect(
        present(inventory.openedViews).views.map((v) => v.name),
        isNot(contains('Work')),
      );
      expect(
        ok(await inventory.accessStatus()).failedAttempts,
        1,
        reason: 'the refused proposal was a guess',
      );
      ok(
        await present(inventory.openedViews)
            .administration(present(inventory.foregroundSession.capture()))
            .create(
              name: 'Work',
              protection: const ViewProtection.pin('794126'),
            ),
      );
      expect(await fixture.credentialRows(), 3);
    });
  });
}
