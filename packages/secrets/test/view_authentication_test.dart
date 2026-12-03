import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart'
    show SecretFailure, UseSecretFailure, ViewId, ViewNotOpenFailure;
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

  // Several credentials, as views made with different PINs leave them.
  Future<void> protect(String view, String pin) => fixture.protect(view, pin);

  Future<int> failedAttempts() async =>
      ok(await inventory.accessStatus()).failedAttempts;

  Future<OpenedViews> authenticate(String pin) async {
    final result = ok(await inventory.authenticate(pin));
    expect(result.attempt.accepted, isTrue);
    return present(result.views);
  }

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
    expect(await failedAttempts(), 0);
  });

  group('with two credentials', () {
    setUp(() async {
      await protect('b', '417263');
      await protect('c', '630859');
      await inventory.lock();
    });

    test('a PIN opens its own views and the views without a PIN, never '
        'another credential\'s', () async {
      final views = await authenticate('417263');
      expect(views.views.map((v) => v.name), ['All', 'Bravo']);
      expect(views.views.every((v) => v.name != 'Charlie'), isTrue);
      expect(
        views.views.singleWhere((v) => v.name == 'Bravo').isProtected,
        isTrue,
      );
    });

    test('an id this session did not open is not a right to it', () async {
      final views = await authenticate('417263');
      for (final id in [const ViewId('c'), const ViewId('unknown')]) {
        final result = await views.activate(
          id,
          session: present(authority.current),
        );
        expect(
          (result as Err).failure,
          isA<ViewNotOpenFailure>(),
          reason: '${id.value} must be refused alike',
        );
      }
      expect(authority.current?.activeView, 'all');
    });

    test('one wrong guess counts one attempt however many credentials '
        'exist', () async {
      final result = ok(await inventory.authenticate('9999'));
      expect(result.attempt.accepted, isFalse);
      expect(result.views, isNull);
      expect(await failedAttempts(), 1);
      expect(inventory.isLocked, isTrue);
    });

    test('a PIN that opens only some credentials does not forgive the '
        'attempts spent on the others', () async {
      ok(await inventory.authenticate('9999'));
      ok(await inventory.authenticate('9999'));
      expect(await failedAttempts(), 2);
      await authenticate('417263');
      expect(await failedAttempts(), 2);
    });

    test('activating another view revokes the first one\'s session', () async {
      final views = await authenticate('417263');
      final first = present(authority.current);
      ok(
        await views.activate(
          const ViewId('b'),
          session: present(authority.current),
        ),
      );
      expect(authority.isCurrent(first), isFalse);
      expect(authority.current?.activeView, 'b');
      final refused = await views.activate(const ViewId('all'), session: first);
      expect((refused as Err).failure, isA<UseSecretFailure>());
      expect(authority.current?.activeView, 'b');
    });

    test('activation requires the caller session', () async {
      final views = await authenticate('417263');
      final session = present(authority.current);
      // Exercise the API boundary even when static argument checks are absent.
      await expectLater(
        () => Function.apply(views.activate, [const ViewId('b')]),
        throwsNoSuchMethodError,
      );
      expect(authority.isCurrent(session), isTrue);
    });

    test('views opened before a lock cannot be used after the next '
        'unlock', () async {
      final stale = await authenticate('417263');
      final beforeLock = present(authority.current);
      await inventory.lock();
      expect(
        await stale.activate(const ViewId('b'), session: beforeLock),
        isA<Err>(),
      );
      expect(stale.views, isEmpty);
      await authenticate('417263');
      final result = await stale.activate(
        const ViewId('b'),
        session: present(authority.current),
      );
      expect(
        (result as Err).failure,
        isA<UseSecretFailure>(),
        reason: 'the opening it belonged to is over',
      );
    });

    test('a session on a view without a PIN setting one keeps the attempts '
        'of the protected views, and spends one', () async {
      ok(await inventory.authenticate('9999'));
      ok(await inventory.authenticate('9999'));
      final views = await authenticate('417263');
      ok(
        await views.activate(
          const ViewId('all'),
          session: present(authority.current),
        ),
      );
      expect(await failedAttempts(), 2);
      ok(await inventory.setCredential('794126'));
      expect(await failedAttempts(), 3);
    });
  });
}
