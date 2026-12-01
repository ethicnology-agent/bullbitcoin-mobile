import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart' show NetworkEnv;
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';
import 'package:settings/generated/l10n/settings_localizations_en.dart';
import 'package:settings/src/domain/usecases/check_installation_wide_stores_usecase.dart';
import 'package:settings/testing.dart';

void main() {
  group('a protected installation (R3)', () {
    late Directory directory;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('settings-r3-');
    });

    tearDown(() => directory.delete(recursive: true));

    test('hides the installation-wide entries only in a build with multiple '
        'views', () async {
      final opened = await openInventoryForTesting(directory, protected: true);
      addTearDown(opened.close);

      final off = await CheckInstallationWideStoresUsecase(
        opened.inventory.installationWideStores,
      ).execute();

      expect(off, multiViewSupported);
    });

    test('without a PIN every build shows them', () async {
      final opened = await openInventoryForTesting(directory);
      addTearDown(opened.close);

      expect(
        await CheckInstallationWideStoresUsecase(
          opened.inventory.installationWideStores,
        ).execute(),
        isFalse,
      );
    });
  });

  for (final environment in NetworkEnv.values) {
    test('on $environment the hidden registry drops exactly the '
        'installation-wide entries', () {
      List<SettingsItemId> ids({required bool off}) => [
        for (final item in buildSettingsItems(
          localization: SettingsLocalizationsEn(),
          isSuperuser: true,
          isDevModeEnabled: true,
          isSpWalletSetup: true,
          accountReady: true,
          installationWideStoresOff: off,
          environment: environment,
        ))
          item.id,
      ];

      final shown = ids(off: false);
      final hidden = ids(off: true);

      for (final id in installationWideSettingsItems) {
        expect(hidden, isNot(contains(id)));
      }
      expect(
        hidden,
        shown.where((id) => !installationWideSettingsItems.contains(id)),
      );
      expect(hidden, containsAll([SettingsItemId.labels, SettingsItemId.logs]));
    });
  }
}
