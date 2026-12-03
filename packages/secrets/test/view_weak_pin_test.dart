import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart'
    show
        BackupRequiredFailure,
        PinCooldownFailure,
        PinRejectedFailure,
        SecretFailure;
import 'package:secrets/src/crypto/access_verifier.dart';
import 'package:secrets/src/data/inventory_store.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

/// A weak PIN is never stored as a new verifier, and its refusal cannot be
/// told apart from the refusal of a PIN with no room left: same failure, same
/// charge, same derivations. A PIN already stored is never judged.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PinStrength', () {
    test('a repeated digit, a consecutive run either way and a common '
        'password are weak', () {
      for (final pin in [
        '000000',
        '7777777',
        '123456',
        '345678',
        '01234567',
        '987654',
        '98765432',
        '159753',
        '8675309',
        '01011980',
      ]) {
        expect(PinStrength.isWeak(pin), isTrue, reason: pin);
      }
    });

    test('other PINs, and a run that wraps around, are not weak', () {
      for (final pin in ['582039', '567890', '890123', '135791', '58203917']) {
        expect(PinStrength.isWeak(pin), isFalse, reason: pin);
      }
    });
  });

  late ViewFixture fixture;
  late SecretsInventory inventory;

  Future<SecretsInventory> open() async => ok(
    await SecretsInventory.open(
      file: fixture.file,
      admission: fixture.admission,
      authority: SessionAuthority(),
    ),
  );

  setUp(() async {
    fixture = await ViewFixture.create();
    inventory = await open();
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  Failure failureOf(Result<Object?, Failure> result) => switch (result) {
    Err(:final failure) => failure,
    Ok() => fail('expected a refusal'),
  };

  Future<int> failedAttempts() async =>
      ok(await inventory.accessStatus()).failedAttempts;

  Future<int> derivations(Future<void> Function() action) async {
    final before = AccessVerifier.derivations;
    await action();
    return AccessVerifier.derivations - before;
  }

  /// Replaces the stored verifier with one of [pin], as an earlier release,
  /// which judged no strength, could have stored it.
  Future<void> storeVerifierOf(String pin) async {
    await inventory.close();
    final opened = await InventoryStore.open(
      fixture.file,
      fixture.admission,
      existing: true,
    );
    final store = (opened as Ok<InventoryStore, Failure>).value;
    try {
      final salt = AccessVerifier.newSalt();
      final verifier = await AccessVerifier.derive(pin, salt);
      await store.database.customStatement(
        'UPDATE credentials SET salt = ?, verifier = ?',
        [salt, verifier],
      );
    } finally {
      await store.close();
    }
    inventory = await open();
  }

  test('a weak first PIN is refused, protects nothing, charges nothing and '
      'arms no cooldown', () async {
    expect(
      failureOf(await inventory.setCredential('123456')),
      isA<PinRejectedFailure>(),
    );
    expect(ok(await inventory.isProtected()), isFalse);
    expect(await fixture.credentialRows(), 0);
    final status = ok(await inventory.accessStatus());
    expect(status.failedAttempts, 0);
    expect(status.remaining, Duration.zero);
    expect(await fixture.lockedUntil(), isNull);
  });

  test('a missing backup is reported before a weak first PIN', () async {
    await inventory.close();
    final proofs = ViewProofs();
    inventory = ok(
      await SecretsInventory.open(
        file: fixture.file,
        admission: fixture.admission,
        backupVerification: proofs,
        authority: SessionAuthority(),
      ),
    );
    await inventory.insertWalletInViewForTesting(
      view: 'all',
      wallet: viewWallet('hot', fingerprint: 'fedcba98', signer: 'local'),
    );
    proofs.missing.add('fedcba98');
    expect(
      failureOf(await inventory.setCredential('123456')),
      isA<BackupRequiredFailure>(),
    );
    proofs.missing.clear();
    expect(
      failureOf(await inventory.setCredential('123456')),
      isA<PinRejectedFailure>(),
    );
    expect(ok(await inventory.isProtected()), isFalse);
    expect(ok(await inventory.accessStatus()).failedAttempts, 0);
  });

  test('a change to a weak PIN is charged once, derives three verifiers and '
      'keeps the PIN in force', () async {
    ok(await inventory.setCredential('582039'));
    late Result<void, Failure> refused;
    final cost = await derivations(
      () async => refused = await inventory.setCredential('987654'),
    );
    expect(failureOf(refused), isA<PinRejectedFailure>());
    expect(cost, 3);
    expect(await failedAttempts(), 1);
    expect(await fixture.credentialRows(), 1);
    await inventory.lock();
    expect(ok(await inventory.unlock('987654')).accepted, isFalse);
    expect(ok(await inventory.unlock('582039')).accepted, isTrue);
  });

  test('a weak PIN proposed during the cooldown is refused as any proposal, '
      'without a charge or a derivation', () async {
    ok(await inventory.setCredential('582039'));
    final later = DateTime.now()
        .add(const Duration(minutes: 1))
        .millisecondsSinceEpoch;
    await fixture.sql([
      'UPDATE access_state SET failed_attempts = 4, '
          'locked_until = $later, cooldown_ms = NULL WHERE singleton = 1',
    ]);
    late Result<void, Failure> refused;
    final cost = await derivations(
      () async => refused = await inventory.setCredential('111111'),
    );
    expect(failureOf(refused), isA<PinCooldownFailure>());
    expect(cost, 0);
    expect(await failedAttempts(), 4);
  });

  test('a weak PIN already stored still unlocks, but proposing it again is '
      'refused like any weak PIN', () async {
    ok(await inventory.setCredential('582039'));
    await storeVerifierOf('111111');
    expect(ok(await inventory.unlock('111111')).accepted, isTrue);
    final before = await failedAttempts();
    late Result<void, Failure> refused;
    final cost = await derivations(
      () async => refused = await inventory.setCredential('111111'),
    );
    expect(failureOf(refused), isA<PinRejectedFailure>());
    expect(cost, 3);
    expect(await failedAttempts(), before + 1);
    expect(await fixture.credentialRows(), 1);
    await inventory.lock();
    expect(ok(await inventory.unlock('111111')).accepted, isTrue);
  });

  test('a four-digit PIN of an earlier release still unlocks', () async {
    ok(await inventory.setCredential('582039'));
    await storeVerifierOf('1234');
    expect(ok(await inventory.unlock('1234')).accepted, isTrue);
  });

  multiViewSuite(() {
    setUp(() async {
      await fixture.sql([
        "INSERT INTO views (id, name, background_enabled) VALUES ('b', 'Bravo', 1)",
        "INSERT INTO views (id, name, background_enabled) VALUES ('c', 'Charlie', 1)",
      ]);
      await inventory.close();
      await fixture.protect('all', '582039', credential: 'x');
      await fixture.protect('b', '630859', credential: 'y');
      await fixture.protect('c', '794126', credential: 'z');
      inventory = await open();
      await inventory.lock();
      ok(await inventory.authenticate('582039'));
    });

    /// What a refused new view leaves observable: the failure, its charge
    /// and its derivations.
    Future<(Failure, int, int)> propose(String pin) async {
      final before = await failedAttempts();
      late Result<ViewSummary, SecretFailure> refused;
      final cost = await derivations(
        () async =>
            refused = await present(inventory.openedViews)
                .administration(present(inventory.foregroundSession.capture()))
                .create(name: 'Work', protection: ViewProtection.pin(pin)),
      );
      return (failureOf(refused), await failedAttempts() - before, cost);
    }

    test('a weak PIN and a PIN with no room left are refused alike', () async {
      final (weak, weakCharge, weakCost) = await propose('123456');
      final (full, fullCharge, fullCost) = await propose('258417');
      expect(weak, isA<PinRejectedFailure>());
      expect(full.runtimeType, weak.runtimeType);
      expect(full.logMessage, weak.logMessage);
      expect((fullCharge, fullCost), (weakCharge, weakCost));
      expect((weakCharge, weakCost), (1, 3));
      expect(await fixture.credentialRows(), 3);
    });

    /// Gives Bravo a weak PIN of its own, as an earlier release could store.
    Future<void> weakBravo() async {
      await inventory.close();
      await fixture.protect('b', '111111', credential: 'w');
      await fixture.sql(["DELETE FROM credentials WHERE id = 'y'"]);
      inventory = await open();
      await inventory.lock();
    }

    Future<List<String>> unlockNames(String pin) async {
      await inventory.lock();
      final views = ok(await inventory.authenticate(pin)).views;
      return views == null ? const [] : [for (final v in views.views) v.name];
    }

    test('a weak PIN another view stores is refused, never joined, and '
        'moves no view', () async {
      await weakBravo();
      ok(await inventory.authenticate('582039'));
      final before = await failedAttempts();
      late Result<void, Failure> refused;
      final cost = await derivations(
        () async => refused = await inventory.setCredential('111111'),
      );
      expect(failureOf(refused), isA<PinRejectedFailure>());
      expect(cost, 3);
      expect(await failedAttempts(), before + 1);
      expect(await fixture.credentialRows(), 3);
      expect(await unlockNames('582039'), ['All']);
      expect(await unlockNames('111111'), ['Bravo']);

      await unlockNames('582039');
      final (failure, charge, viewCost) = await propose('111111');
      expect(failure, isA<PinRejectedFailure>());
      expect((charge, viewCost), (1, 3));
      expect(
        present(inventory.openedViews).views.map((v) => v.name),
        isNot(contains('Work')),
      );
      expect(await unlockNames('111111'), ['Bravo']);
    });

    test('a view opened with a stored weak PIN still gives a new view its '
        'PIN without a proposal', () async {
      await weakBravo();
      ok(await inventory.authenticate('111111'));
      final before = await failedAttempts();
      final work = ok(
        await present(inventory.openedViews)
            .administration(present(inventory.foregroundSession.capture()))
            .create(name: 'Work'),
      );
      expect(work.isProtected, isTrue);
      expect(await failedAttempts(), before);
      expect(await unlockNames('111111'), ['Bravo', 'Work']);
    });

    test('a weak PIN is refused for a new view below the limit', () async {
      await inventory.close();
      await fixture.protect('c', '582039', credential: 'x');
      inventory = await open();
      await inventory.lock();
      ok(await inventory.authenticate('582039'));
      final rows = await fixture.credentialRows();
      final (failure, charge, cost) = await propose('121212');
      expect(failure, isA<PinRejectedFailure>());
      expect((charge, cost), (1, 3));
      expect(await fixture.credentialRows(), rows);
    });
  });
}
