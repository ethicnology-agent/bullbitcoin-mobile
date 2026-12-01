import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';

import 'support/view_fixture.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('installation-wide-');
  });

  tearDown(() => directory.delete(recursive: true));

  test('without a credential the installation-wide stores stay on', () async {
    final opened = await openInventoryForTesting(directory);
    addTearDown(opened.close);

    expect(await opened.inventory.installationWideStores.off(), isFalse);
  });

  test('one protected view turns them off only in a build with multiple '
      'views', () async {
    final opened = await openInventoryForTesting(directory, protected: true);
    addTearDown(opened.close);

    expect(
      await opened.inventory.installationWideStores.off(),
      multiViewSupported,
      reason: 'a release build keeps every installation-wide store',
    );
  });

  test('the answer is read again: creating a PIN in the session turns them '
      'off at once, and locking does not turn them back on', () async {
    final opened = await openInventoryForTesting(directory);
    addTearDown(opened.close);
    final stores = opened.inventory.installationWideStores;
    expect(await stores.off(), isFalse);

    ok(await opened.inventory.setCredential('1234'));
    expect(await stores.off(), multiViewSupported);

    expect(await opened.inventory.lock(), isTrue);
    expect(await stores.off(), multiViewSupported);
  });

  multiViewSuite(() {
    test('an unreadable answer is off', () async {
      final opened = await openInventoryForTesting(directory);
      final stores = opened.inventory.installationWideStores;
      await opened.close();

      expect(await stores.off(), isTrue);
    });
  });
}
