import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart'
    show
        BackupRequiredFailure,
        FirstPinRequiredFailure,
        PinCooldownFailure,
        PinTooShortFailure;
import 'package:secrets/src/crypto/access_verifier.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

void main() => multiViewSuite(_suite);

/// A new view takes the PIN of the view in use, or a PIN of its own, in the
/// same transaction as the view itself.
void _suite() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const seed = 'fedcba98';

  late ViewFixture fixture;
  late SessionAuthority authority;
  late ViewProofs proofs;
  late SecretsInventory inventory;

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
    await inventory.insertWalletInViewForTesting(
      view: 'all',
      wallet: viewWallet('hot', fingerprint: seed, signer: 'local'),
    );
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  ViewAdministration administration() =>
      present(inventory.openedViews)
          .administration(present(inventory.foregroundSession.capture()));

  Future<int> viewCount() async => present(inventory.openedViews).views.length;

  Future<int> failedAttempts() async =>
      ok(await inventory.accessStatus()).failedAttempts;

  Future<List<String>> unlock(String pin) async {
    await inventory.lock();
    final views = ok(await inventory.authenticate(pin)).views;
    return views == null ? const [] : [for (final v in views.views) v.name];
  }

  Failure refusal(Result<Object?, Failure> result) => switch (result) {
    Err(:final failure) => failure,
    Ok() => fail('expected a refusal'),
  };

  test(
    'without a PIN anywhere a new view has none and Mirage stays off',
    () async {
      final work = ok(await administration().create(name: 'Work'));
      expect(work.isProtected, isFalse);
      expect(await fixture.credentialRows(), 0);
      expect(await fixture.mirageActive(), isFalse);
    },
  );

  test('a PIN of its own needs the first PIN, and writes nothing', () async {
    expect(
      refusal(
        await administration().create(
          name: 'Work',
          protection: const ViewProtection.pin('630859'),
        ),
      ),
      isA<FirstPinRequiredFailure>(),
    );
    expect(await viewCount(), 1);
  });

  test(
    'first protection and creation commit together after backup proof',
    () async {
      proofs.missing.add(seed);
      final denied = await administration().create(
        name: 'Work',
        protection: const ViewProtection.first('582039'),
      );
      expect(refusal(denied), isA<BackupRequiredFailure>());
      expect(await viewCount(), 1);
      expect(await fixture.credentialRows(), 0);
      expect(await fixture.mirageActive(), isFalse);
      proofs.missing.clear();
      final work = ok(
        await administration().create(
          name: 'Work',
          protection: const ViewProtection.first('582039'),
        ),
      );
      expect(work.isProtected, isTrue);
      expect(
        present(inventory.openedViews).views.every((view) => view.isProtected),
        isTrue,
      );
      expect(await unlock('582039'), containsAll(['Work', 'All']));
    },
  );

  test('first protection can give the new view a separate PIN', () async {
    final work = ok(
      await administration().create(
        name: 'Work',
        protection: const ViewProtection.first('582039', own: '630859'),
      ),
    );
    expect(work.isProtected, isTrue);
    expect(await fixture.credentialRows(), 2);
    expect(await fixture.mirageActive(), isTrue);
    expect(await unlock('630859'), ['Work']);
    expect(await unlock('582039'), ['All']);
  });

  test(
    'changing one view PIN leaves its siblings on the original PIN',
    () async {
      ok(await inventory.setCredential('582039'));
      final work = ok(await administration().create(name: 'Work'));
      ok(await administration().setPin(work.id, '630859'));
      expect(await unlock('630859'), ['Work']);
      expect(await unlock('582039'), ['All']);
    },
  );

  test(
    'a failed split assignment rolls back the new view and both PINs',
    () async {
      await fixture.sql([
        "CREATE TRIGGER reject_split BEFORE UPDATE OF credential_id ON views "
            "WHEN NEW.name = 'Work' AND OLD.credential_id IS NOT NULL "
            "BEGIN SELECT RAISE(ABORT, 'reject split assignment'); END",
      ]);
      final denied = await administration().create(
        name: 'Work',
        protection: const ViewProtection.first('582039', own: '630859'),
      );
      expect(denied, isA<Err>());
      expect(await viewCount(), 1);
      expect(await fixture.credentialRows(), 0);
      expect(await fixture.mirageActive(), isFalse);
      expect(ok(await inventory.isProtected()), isFalse);
    },
  );

  test(
    'first view creation reports missing backup before weak protection',
    () async {
      proofs.missing.add(seed);
      final denied = await administration().create(
        name: 'Work',
        protection: const ViewProtection.first('111111'),
      );
      expect(refusal(denied), isA<BackupRequiredFailure>());
      expect(await viewCount(), 1);
      expect(await fixture.credentialRows(), 0);
    },
  );

  group('with a PIN', () {
    setUp(() async => ok(await inventory.setCredential('582039')));

    test('a new view takes the PIN in use and turns Mirage on', () async {
      expect(await fixture.mirageActive(), isFalse);
      final work = ok(
        await administration().create(
          name: 'Work',
          secrets: {Fingerprint(seed)},
        ),
      );
      expect(work.isProtected, isTrue);
      expect(await fixture.credentialRows(), 1);
      expect(await fixture.mirageActive(), isTrue);
      expect(await failedAttempts(), 0, reason: 'nothing was proposed');
      expect(await unlock('582039'), ['All', 'Work']);
    });

    test('a PIN of its own is charged, opens only its view, and turns '
        'Mirage on', () async {
      final work = ok(
        await administration().create(
          name: 'Work',
          protection: const ViewProtection.pin('630859'),
        ),
      );
      expect(work.isProtected, isTrue);
      expect(await failedAttempts(), 1);
      expect(await fixture.credentialRows(), 2);
      expect(await fixture.mirageActive(), isTrue);
      expect(await unlock('630859'), ['Work']);
      expect(await unlock('582039'), ['All']);
    });

    test('a view PIN whose write fails leaves no verifier behind', () async {
      await fixture.sql([
        'CREATE TRIGGER refuse_insert BEFORE INSERT ON credentials '
            "BEGIN SELECT RAISE(ABORT, 'refused'); END",
      ]);
      final derived = AccessVerifier.derived = [];
      addTearDown(() => AccessVerifier.derived = null);
      expect(
        await administration().create(
          name: 'Work',
          protection: const ViewProtection.pin('630859'),
        ),
        isA<Err>(),
      );
      expect(derived, isNotEmpty);
      for (final buffer in derived) {
        expect(buffer.every((byte) => byte == 0), isTrue);
      }
      expect(await viewCount(), 1);
    });

    test('a PIN already in use joins its credential', () async {
      ok(
        await administration().create(
          name: 'Work',
          protection: const ViewProtection.pin('582039'),
        ),
      );
      expect(await fixture.credentialRows(), 1);
      expect(await failedAttempts(), 1);
      expect(await unlock('582039'), ['All', 'Work']);
    });

    test('a short PIN is refused and writes nothing', () async {
      expect(
        refusal(
          await administration().create(
            name: 'Work',
            protection: const ViewProtection.pin('2222'),
          ),
        ),
        isA<PinTooShortFailure>(),
      );
      expect(await viewCount(), 1);
      expect(await failedAttempts(), 0);
    });

    test('a PIN proposed during the cooldown writes nothing', () async {
      final later = DateTime.now()
          .add(const Duration(minutes: 1))
          .millisecondsSinceEpoch;
      await fixture.sql([
        'UPDATE access_state SET failed_attempts = 4, '
            'locked_until = $later WHERE singleton = 1',
      ]);
      expect(
        refusal(
          await administration().create(
            name: 'Work',
            protection: const ViewProtection.pin('630859'),
          ),
        ),
        isA<PinCooldownFailure>(),
      );
      expect(await viewCount(), 1);
      expect(await failedAttempts(), 4);
      expect(await fixture.credentialRows(), 1);
    });

    test('a deadline left by a clock that ran ahead is bounded and kept '
        'when a new view is refused', () async {
      final years = DateTime.now()
          .add(const Duration(days: 3650))
          .millisecondsSinceEpoch;
      await fixture.sql([
        'UPDATE access_state SET failed_attempts = 4, '
            'locked_until = $years WHERE singleton = 1',
      ]);
      expect(
        refusal(
          await administration().create(
            name: 'Work',
            protection: const ViewProtection.pin('630859'),
          ),
        ),
        isA<PinCooldownFailure>(),
      );
      final until = present(await fixture.lockedUntil());
      expect(
        until,
        lessThanOrEqualTo(
          DateTime.now()
              .add(const Duration(seconds: 61))
              .millisecondsSinceEpoch,
        ),
      );
    });

    test(
      'a seed without a backup keeps the new view from being created',
      () async {
        proofs.missing.add(seed);
        expect(
          refusal(
            await administration().create(
              name: 'Work',
              secrets: {Fingerprint(seed)},
            ),
          ),
          isA<BackupRequiredFailure>(),
        );
        expect(await viewCount(), 1);
        expect(await fixture.mirageActive(), isFalse);
      },
    );
  });
}
