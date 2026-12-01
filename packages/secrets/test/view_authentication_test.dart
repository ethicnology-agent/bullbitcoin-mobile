import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart'
    show
        MixedViewProtectionFailure,
        PinRemovalRefusedFailure,
        SecretFailure,
        UseSecretFailure,
        ViewId,
        ViewNotOpenFailure;
import 'package:secrets/src/crypto/access_verifier.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

void main() => multiViewSuite(_suite);

void _suite() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;
  late SessionAuthority authority;
  late SecretsInventory inventory;

  setUp(() async {
    fixture = await ViewFixture.create();
    await fixture.sql([
      "INSERT INTO views (id, name, background_enabled) VALUES ('b', 'Bravo', 1)",
      "INSERT INTO views (id, name, background_enabled) VALUES ('c', 'Charlie', 1)",
    ]);
    authority = SessionAuthority();
    inventory = ok(
      await SecretsInventory.open(
        file: fixture.file,
        admission: fixture.admission,
        authority: authority,
      ),
    );
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  /// The first PIN, from the view in use: it protects every view.
  Future<void> firstPin(String pin) async =>
      ok(await inventory.setCredential(pin));

  /// "Use a different PIN" for an opened view.
  /// The view in use holds '1111' in every group that calls it.
  Future<void> ownPin(String view, String pin) async => ok(
    await present(inventory.openedViews).administration
        .setPin(ViewId(view), pin, currentPin: '1111'),
  );

  Future<OpenedViews> authenticate(String pin) async {
    final result = ok(await inventory.authenticate(pin));
    expect(result.attempt.accepted, isTrue);
    return present(result.views);
  }

  Future<List<String>> names(String pin) async =>
      (await authenticate(pin)).views.map((v) => v.name).toList();

  Future<int> attempts(String view) async =>
      present((await fixture.credentials())[view]).attempts;

  test('the live session names its views and none while locked', () async {
    expect(inventory.activeView, const ViewId('all'));
    expect(inventory.openedViews?.views.map((v) => v.name), [
      'All',
      'Bravo',
      'Charlie',
    ]);
    await inventory.lock();
    expect(inventory.activeView, isNull);
    expect(inventory.openedViews, isNull);
  });

  test('with no credential anywhere every view opens and no attempt is '
      'counted', () async {
    expect(inventory.isLocked, isFalse);
    ok(await inventory.lock().then((_) => const Ok<void, SecretFailure>(null)));
    final views = await authenticate('');
    expect(views.views.map((v) => v.name), ['All', 'Bravo', 'Charlie']);
    expect(ok(await inventory.accessStatus()).failedAttempts, 0);
  });

  test('the first PIN protects every view at once', () async {
    await firstPin('1111');
    final credentials = await fixture.credentials();
    expect(credentials.keys, unorderedEquals(['all', 'b', 'c']));
    expect(credentials.values.map((c) => c.id).toSet(), hasLength(1));
    expect(
      present(inventory.openedViews).views.every((v) => v.isProtected),
      isTrue,
    );
  });

  group('with two credentials', () {
    setUp(() async {
      await firstPin('1111');
      await ownPin('c', '2222');
      await inventory.lock();
    });

    test('a PIN opens its own views, never another credential\'s', () async {
      expect(await names('1111'), ['All', 'Bravo']);
      await inventory.lock();
      expect(await names('2222'), ['Charlie']);
    });

    test('an id this session did not open is not a right to it', () async {
      final views = await authenticate('1111');
      for (final id in [const ViewId('c'), const ViewId('unknown')]) {
        final result = await views.activate(id);
        expect(
          (result as Err).failure,
          isA<ViewNotOpenFailure>(),
          reason: '${id.value} must be refused alike',
        );
      }
      expect(authority.current?.activeView, 'all');
    });

    test('a wrong guess counts against every credential it was compared '
        'with, and no count is shown', () async {
      final result = ok(await inventory.authenticate('9999'));
      expect(result.attempt.accepted, isFalse);
      expect(result.views, isNull);
      expect(result.attempt.failedAttempts, 0, reason: 'no count with views');
      expect(await attempts('all'), 1);
      expect(await attempts('c'), 1);
      expect(inventory.isLocked, isTrue);
    });

    test('a decoy unlock never resets another credential\'s counter', () async {
      ok(await inventory.authenticate('9999'));
      ok(await inventory.authenticate('9999'));
      await authenticate('2222');
      expect(await attempts('c'), 0);
      expect(await attempts('all'), 2, reason: 'only the match is forgiven');
    });

    test('a credential in its cooldown is derived but not compared, and keeps '
        'its counter and deadline', () async {
      await fixture.cool('all');
      final before = present((await fixture.credentials())['all']);
      final derived = AccessVerifier.derivations;
      final refused = ok(await inventory.authenticate('1111'));
      expect(AccessVerifier.derivations - derived, 2, reason: 'both derived');
      expect(refused.attempt.accepted, isFalse, reason: 'not compared');
      expect(refused.attempt.remaining, Duration.zero, reason: 'the shortest');
      final after = present((await fixture.credentials())['all']);
      expect((after.attempts, after.until), (before.attempts, before.until));
      expect(await attempts('c'), 1, reason: 'the compared one was charged');
      expect(await names('2222'), ['Charlie']);
      final still = present((await fixture.credentials())['all']);
      expect((still.attempts, still.until), (before.attempts, before.until));
    });

    test('a deadline whose cooldown is over is not shown', () async {
      final past = DateTime.now()
          .subtract(const Duration(minutes: 1))
          .millisecondsSinceEpoch;
      await fixture.sql([
        'UPDATE credentials SET failed_attempts = 3, locked_until = $past',
      ]);
      final status = ok(await inventory.accessStatus());
      expect(status.remaining, Duration.zero);
      expect(status.lockedUntil, isNull);
    });

    test('activating another view revokes the first one\'s session', () async {
      final views = await authenticate('1111');
      final first = present(authority.current);
      ok(await views.activate(const ViewId('b')));
      expect(authority.isCurrent(first), isFalse);
      expect(authority.current?.activeView, 'b');
    });

    test('views opened before a lock cannot be used after the next '
        'unlock', () async {
      final stale = await authenticate('1111');
      await inventory.lock();
      expect(await stale.activate(const ViewId('b')), isA<Err>());
      expect(stale.views, isEmpty);
      await authenticate('1111');
      final result = await stale.activate(const ViewId('b'));
      expect(
        (result as Err).failure,
        isA<UseSecretFailure>(),
        reason: 'the opening it belonged to is over',
      );
    });

    test(
      'a view without a credential is never opened once one exists',
      () async {
        await fixture.sql([
          "UPDATE views SET credential_id = NULL WHERE id = 'b'",
        ]);
        final before = await fixture.credentials();
        final result = await inventory.authenticate('1111');
        expect((result as Err).failure, isA<MixedViewProtectionFailure>());
        expect(inventory.isLocked, isTrue);
        expect(await inventory.resumeUnprotected(), isA<Err>());
        expect(await fixture.credentials(), before, reason: 'nothing counted');
      },
    );

    test('removing a PIN is refused', () async {
      await authenticate('1111');
      final refused = await inventory.removeCredential();
      expect((refused as Err).failure, isA<PinRemovalRefusedFailure>());
      expect(ok(await inventory.isProtected()), isTrue);
      expect((await fixture.credentials()).keys, hasLength(3));
    });
  });

  group('a credential shared by two views', () {
    setUp(() async {
      await firstPin('1111');
      await ownPin('c', '2222');
    });

    test('changing it moves every view that shares it', () async {
      ok(await inventory.setCredential('5555', currentPin: '1111'));
      await inventory.lock();
      expect(ok(await inventory.authenticate('1111')).views, isNull);
      expect(await names('5555'), ['All', 'Bravo']);
    });

    test('a different PIN moves one view off, with background off, and leaves '
        'the others', () async {
      await ownPin('b', '3333');
      expect(
        present(inventory.openedViews).views
            .singleWhere((v) => v.name == 'Bravo')
            .backgroundEnabled,
        isFalse,
      );
      await inventory.lock();
      expect(await names('1111'), ['All']);
      await inventory.lock();
      expect(await names('3333'), ['Bravo']);
    });

    test('the credential a view leaves is deleted with it', () async {
      expect(await fixture.credentialRows(), 2);
      await ownPin('c', '4444');
      expect(
        await fixture.credentialRows(),
        2,
        reason: '2222 had no other view',
      );
      await inventory.lock();
      expect(ok(await inventory.authenticate('2222')).views, isNull);
      expect(await names('4444'), ['Charlie']);
    });
  });
}
