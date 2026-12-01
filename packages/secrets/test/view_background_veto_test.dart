import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

/// M5: with multiple views supported and any credential present, the locked
/// background worker reads no descriptor and creates no notification producer.
/// The ordinary run proves a build without multiple views is unchanged; the
/// run with `--dart-define=BULL_MULTI_VIEW=true` proves the veto.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;
  late SessionAuthority authority;
  late SecretsInventory inventory;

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
    ok(await inventory.registerWallet(viewWallet('watch')));
    ok(await inventory.setBackgroundEnabled(true));
  });

  tearDown(() async {
    await inventory.close();
    await fixture.close();
  });

  Future<({List<String> ids, bool vetoed})> background() async {
    final catalog = ok(
      await BackgroundWalletDescriptors.open(
        file: fixture.file,
        admission: fixture.admission,
      ),
    );
    try {
      return (
        ids: ok(await catalog.list()).map((d) => d.id).toList(),
        vetoed: await catalog.backgroundVetoed(),
      );
    } finally {
      await catalog.close();
    }
  }

  Future<bool> arkVetoed() async {
    final access = ok(
      await ArkBackgroundAccess.open(
        file: fixture.file,
        admission: fixture.admission,
      ),
    );
    try {
      return await access.backgroundVetoed();
    } finally {
      await access.close();
    }
  }

  test('without a credential the worker reads descriptors as before', () async {
    final read = await background();
    expect(read.ids, [viewWallet('watch').id]);
    expect(read.vetoed, isFalse);
    expect(await arkVetoed(), isFalse);
  });

  test('one protected view: vetoed only in a build with multiple views, '
      'whatever the number of views', () async {
    ok(await inventory.setCredential('1234'));
    expect(await inventory.lock(), isTrue);

    final read = await background();
    expect(read.vetoed, multiViewSupported);
    expect(await arkVetoed(), multiViewSupported);
    expect(
      read.ids,
      multiViewSupported ? isEmpty : [viewWallet('watch').id],
      reason: 'a build without multiple views keeps today\'s background sync',
    );
  });

  test('creating a PIN signals the veto change only in a build with multiple '
      'views', () async {
    final signals = <bool>[];
    final subscription = inventory.backgroundVetoChanges.listen(signals.add);
    addTearDown(subscription.cancel);

    ok(await inventory.setCredential('1234'));
    await pumpEventQueue();

    expect(signals, multiViewSupported ? [true] : isEmpty);
  });

  test('removing the PIN signals the veto read again, whatever the command '
      'answers', () async {
    ok(await inventory.setCredential('1234'));
    final signals = <bool>[];
    final subscription = inventory.backgroundVetoChanges.listen(signals.add);
    addTearDown(subscription.cancel);

    final removed = await inventory.removeCredential();
    expect(removed, isA<Result<void, SecretFailure>>());
    await pumpEventQueue();

    expect(
      signals,
      multiViewSupported ? [(await background()).vetoed] : isEmpty,
    );
  });

  multiViewSuite(() {
    test('a credential on another view vetoes every descriptor and every '
        'Ark reminder of the unprotected view', () async {
      final secrets = Secrets(
        scratchDirectory: () async => fixture.directory.path,
        authority: authority,
      );
      authority.grant('all');
      final parent = ok(await secrets.generate()).id;
      ok(
        await inventory.registerWallet(
          viewWallet('local', signer: 'local', fingerprint: parent.hex),
        ),
      );
      final access = ok(
        await ArkBackgroundAccess.open(
          file: fixture.file,
          admission: fixture.admission,
        ),
      );
      addTearDown(access.close);
      expect(await access.mayNotify(parent), isTrue);
      expect((await background()).ids, hasLength(2));

      await fixture.sql([
        "INSERT INTO views (id, name, background_enabled) VALUES ('b', 'B', 0)",
        "INSERT INTO credentials (id, scheme, salt, params, verifier) "
            "VALUES ('pin', 's', x'00', 'p', x'00')",
        "UPDATE views SET credential_id = 'pin' WHERE id = 'b'",
      ]);

      final read = await background();
      expect(read.ids, isEmpty);
      expect(read.vetoed, isTrue);
      expect(await access.backgroundVetoed(), isTrue);
      expect(
        await access.mayNotify(parent),
        isFalse,
        reason: 'no Ark alarm is scheduled or re-armed while locked',
      );
    });
  });
}
