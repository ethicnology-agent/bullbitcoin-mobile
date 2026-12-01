import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart' show ViewId, ViewsUnsupportedFailure;
import 'package:secrets/src/crypto/access_verifier.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

/// An installation with one view and at most one PIN behaves under the
/// per-credential rules exactly as it did with one installation-wide counter:
/// these run in the ordinary suite, as release builds do.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;
  late SecretsInventory inventory;

  setUp(() async {
    fixture = await ViewFixture.create();
    inventory = ok(
      await SecretsInventory.open(
        file: fixture.file,
        admission: fixture.admission,
        authority: SessionAuthority(),
      ),
    );
    ok(await inventory.setCredential('1111'));
    await inventory.lock();
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  Future<AccessAttempt> unlock(String pin) async =>
      ok(await inventory.unlock(pin));

  /// The count the unlock screen may show: none in a build with views.
  int shown(int failures) => multiViewSupported ? 0 : failures;

  test(
    'the counter, the cooldown and the match keep their behaviour',
    () async {
      for (var failures = 1; failures <= 3; failures++) {
        final refused = await unlock('0000');
        expect(refused.accepted, isFalse);
        expect(refused.failedAttempts, shown(failures));
        expect(refused.remaining, Duration.zero);
      }
      final cooled = await unlock('0000');
      expect(cooled.failedAttempts, shown(4));
      expect(cooled.remaining, greaterThan(const Duration(seconds: 29)));
      expect(cooled.lockedUntil, isNotNull);

      final derived = AccessVerifier.derivations;
      final blocked = await unlock('1111');
      expect(blocked.accepted, isFalse, reason: 'not compared while cooling');
      expect(blocked.failedAttempts, shown(4), reason: 'nor counted');
      expect(AccessVerifier.derivations - derived, 1);
      final status = ok(await inventory.accessStatus());
      expect(status.failedAttempts, shown(4));
      expect(status.lockedUntil, cooled.lockedUntil);

      await fixture.warm('all');
      final accepted = await unlock('1111');
      expect(accepted.accepted, isTrue);
      expect(accepted.failedAttempts, 0);
      expect(accepted.lockedUntil, isNull);
      expect(inventory.isLocked, isFalse);
    },
  );

  test(
    'changing the PIN keeps one credential and forgets the old PIN',
    () async {
      await unlock('1111');
      ok(await inventory.setCredential('2222', currentPin: '1111'));
      expect(await fixture.credentialRows(), 1);
      await inventory.lock();
      expect((await unlock('1111')).accepted, isFalse);
      expect((await unlock('2222')).accepted, isTrue);
      expect(ok(await inventory.accessStatus()).failedAttempts, 0);
    },
  );

  test('removing the PIN opens the view without one, as before', () async {
    await unlock('1111');
    ok(await inventory.removeCredential(currentPin: '1111'));
    expect(ok(await inventory.isProtected()), isFalse);
    expect(await fixture.credentialRows(), 0);
    await inventory.lock();
    expect(await inventory.resumeUnprotected(), isA<Ok>());
  }, skip: multiViewSupported ? 'a build with views refuses removal' : false);

  test('a build with one view has no different PIN per view', () async {
    await unlock('1111');
    final refused = await present(inventory.openedViews).administration
        .setPin(const ViewId('all'), '2222', currentPin: '1111');
    expect((refused as Err).failure, isA<ViewsUnsupportedFailure>());
    await inventory.lock();
    expect((await unlock('1111')).accepted, isTrue);
  }, skip: multiViewSupported ? 'a build with views has one' : false);

  test('setting the same PIN again clears its counter and deadline', () async {
    await unlock('1111');
    await fixture.sqlWhileOpen(inventory, [
      'UPDATE credentials SET failed_attempts = 2',
    ]);
    ok(await inventory.setCredential('1111', currentPin: '1111'));
    expect(await fixture.credentialRows(), 1);
    final counters = present((await fixture.credentials())['all']);
    expect((counters.attempts, counters.until), (0, null));
    await inventory.lock();
    expect((await unlock('1111')).accepted, isTrue);
  });
}
