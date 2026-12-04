import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/ark_renewal.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/secrets.dart'
    show
        DatabaseFileUnavailable,
        DatabaseOpenFailure,
        DatabaseViewsUnsupported,
        SecretFailure;

import 'support/view_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;

  setUp(() async => fixture = await ViewFixture.create());
  tearDown(() async => fixture.close());

  Future<List<Object?>> open() async {
    final inventory = await SecretsInventory.open(
      file: fixture.file,
      admission: fixture.admission,
      authority: SessionAuthority(),
    );
    final descriptors = await BackgroundWalletDescriptors.open(
      file: fixture.file,
      admission: fixture.admission,
    );
    final notify = await ArkBackgroundAccess.open(
      file: fixture.file,
      admission: fixture.admission,
    );
    final renewal = await ArkRenewalSecrets.open(
      file: fixture.file,
      admission: fixture.admission,
    );
    final results = [inventory, descriptors, notify, renewal];
    if (inventory case Ok(:final value)) await value.close();
    if (descriptors case Ok(:final value)) await value.close();
    if (notify case Ok(:final value)) await value.close();
    if (renewal case Ok(:final value)) await value.close();
    return results;
  }

  void expectEveryOpener(List<Object?> results, {required bool supported}) {
    expect(results, hasLength(4));
    for (final result in results) {
      if (supported) {
        expect(result, isA<Ok>());
      } else {
        expect(result, isA<Err>());
        expect(
          (present(result) as Err).failure,
          isA<DatabaseViewsUnsupported>(),
        );
      }
    }
  }

  const second =
      "INSERT INTO views (id, name, background_enabled) VALUES ('b', 'B', 1)";

  test('the initial layout opens in every opener', () async {
    expectEveryOpener(await open(), supported: true);
  });

  test('a second view opens in every opener of every build', () async {
    await fixture.sql([second]);
    expectEveryOpener(await open(), supported: true);
  });

  test('a file without the initial view still opens', () async {
    await fixture.sql([second, "DELETE FROM views WHERE id = 'all'"]);
    final results = await open();
    // The other openers read nothing of 'all'.
    expect(results.skip(1), everyElement(isA<Ok>()));
  });

  test('zero views are refused by every opener', () async {
    await fixture.sql(["DELETE FROM views"]);
    expectEveryOpener(await open(), supported: false);
  });

  test(
    'a credential reference with no row is refused by every opener',
    () async {
      await fixture.sql([
        'PRAGMA foreign_keys = OFF',
        "UPDATE views SET credential_id = 'missing' WHERE id = 'all'",
      ]);
      expectEveryOpener(await open(), supported: false);
    },
  );

  test('a missing access state is refused by every opener', () async {
    await fixture.sql(['DELETE FROM access_state']);
    expect(await open(), everyElement(isA<Err>()));
  });

  test('the refusal is not a damaged or unreadable file', () async {
    await fixture.sql(["DELETE FROM views"]);
    final result = await SecretsInventory.open(
      file: fixture.file,
      admission: fixture.admission,
      authority: SessionAuthority(),
    );
    final failure =
        (result as Err<SecretsInventory, DatabaseOpenFailure>).failure;
    expect(failure, isNot(isA<DatabaseFileUnavailable>()));
    expect(failure, isA<DatabaseViewsUnsupported>());
  });

  test('a second view is created in every build and leaves the file '
      'readable by every opener', () async {
    final inventory = (await SecretsInventory.open(
      file: fixture.file,
      admission: fixture.admission,
      authority: SessionAuthority(),
    ) as Ok<SecretsInventory, DatabaseOpenFailure>).value;
    await inventory.lock();
    final opened = present(
      (await inventory.authenticate(
        '',
      ) as Ok<ViewAuthentication, SecretFailure>).value.views,
    );
    expect(
      await opened
          .administration(present(inventory.foregroundSession.capture()))
          .create(name: 'Second'),
      isA<Ok<ViewSummary, SecretFailure>>(),
    );
    expect(opened.views.map((v) => v.name), ['All', 'Second']);
    await inventory.close();
    for (final result in await open()) {
      expect(result, isA<Ok>());
    }
  });
}
