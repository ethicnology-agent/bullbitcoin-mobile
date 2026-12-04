import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/custody.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

void main() => multiViewSuite(_suite);

/// A write the caller decided for its view never lands in the view a switch
/// opened in between.
void _suite() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;
  late SessionAuthority authority;
  late SecretsInventory inventory;
  late OpenedViews opened;
  late ViewId work;
  final watch = viewWallet('watch');

  setUp(() async {
    fixture = await ViewFixture.create();
    authority = SessionAuthority();
    inventory = ok(
      await SecretsInventory.open(
        file: fixture.file,
        admission: fixture.admission,
        backupVerification: ViewProofs(),
        authority: authority,
      ),
    );
    await inventory.lock();
    opened = present(ok(await inventory.authenticate('')).views);
    work = ok(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Work'),
    ).id;
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  Future<List<String>> listed() async => [
    for (final wallet in ok(await inventory.listWallets())) wallet.id,
  ];

  test('a registration bound to the session the caller checked is refused '
      'after a switch, and writes nothing', () async {
    final checked = present(authority.current);
    // Another custody command runs while the caller is between its check and
    // the write; the user switches view meanwhile.
    final busy = Completer<void>();
    final holding = CustodyLock.run(() => busy.future);
    final write = inventory.registerWallet(watch, session: checked);
    ok(await opened.activate(work, session: present(authority.current)));
    busy.complete();
    await holding;
    expect(
      (await write as Err).failure,
      isA<UseSecretFailure>(),
      reason: 'the session changed',
    );
    expect(await listed(), isEmpty, reason: 'nothing landed in Work');
    ok(
      await opened.activate(
        const ViewId('all'),
        session: present(authority.current),
      ),
    );
    expect(await listed(), isEmpty);
  });

  test(
    'a queued removal cannot remove a wallet from either view after a switch',
    () async {
      final session = present(authority.current);
      ok(await inventory.registerWallet(watch, session: session));
      final shared = ok(
        await opened
            .administration(present(inventory.foregroundSession.capture()))
            .create(name: 'Shared', publicWallets: {watch.id}),
      ).id;

      final busy = Completer<void>();
      final holding = CustodyLock.run(() => busy.future);
      final write = inventory.removeWallet(watch.id, session: session);
      ok(await opened.activate(shared, session: present(authority.current)));
      busy.complete();
      await holding;

      expect((await write as Err).failure, isA<UseSecretFailure>());
      expect(await listed(), [watch.id]);
      ok(
        await opened.activate(
          const ViewId('all'),
          session: present(authority.current),
        ),
      );
      expect(await listed(), [watch.id]);
    },
  );

  test(
    'a captured administration cannot change a PIN after switching',
    () async {
      final checked = present(inventory.foregroundSession.capture());
      final administration = opened.administration(checked);
      ok(await opened.activate(work, session: present(authority.current)));
      expect(
        await administration.setPin(work, '582039'),
        isA<Err<void, SecretFailure>>().having(
          (result) => result.failure,
          'failure',
          isA<UseSecretFailure>(),
        ),
      );
      expect(ok(await inventory.isProtected()), isFalse);
    },
  );

  test(
    'a background write updates its summary and refuses a retired token',
    () async {
      final source = present(inventory.activeView);
      final checked = present(inventory.foregroundSession.capture());
      ok(await inventory.setBackgroundEnabled(false, session: checked));
      expect(
        opened.views.singleWhere((view) => view.id == source).backgroundEnabled,
        isFalse,
      );
      ok(await opened.activate(work, session: present(authority.current)));
      expect(
        await inventory.setBackgroundEnabled(false, session: checked),
        isA<Err<void, SecretFailure>>().having(
          (result) => result.failure,
          'failure',
          isA<UseSecretFailure>(),
        ),
      );
      expect(
        opened.views.singleWhere((view) => view.id == work).backgroundEnabled,
        isTrue,
      );
    },
  );

  test(
    'background grants are restored from storage on the next unlock',
    () async {
      final original = present(inventory.activeView);
      ok(
        await inventory.setBackgroundEnabled(
          false,
          session: present(inventory.foregroundSession.capture()),
        ),
      );
      ok(await opened.activate(work, session: present(authority.current)));
      await inventory.lock();
      final reopened = present(ok(await inventory.authenticate('')).views);
      expect(
        reopened.views
            .singleWhere((view) => view.id == original)
            .backgroundEnabled,
        isFalse,
      );
      expect(
        reopened.views.singleWhere((view) => view.id == work).backgroundEnabled,
        isTrue,
      );
    },
  );

  test('a registration bound to the live session is written', () async {
    ok(
      await inventory.registerWallet(
        watch,
        session: present(authority.current),
      ),
    );
    expect(await listed(), [watch.id]);
  });
}
