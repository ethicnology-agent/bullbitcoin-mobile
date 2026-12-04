import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:mocktail/mocktail.dart';
import 'package:preferences/preferences.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/testing.dart';
import 'package:silent/src/domain/repositories/sp_auto_scan_repository.dart';
import 'package:silent/src/domain/repositories/sp_backend_config_repository.dart';
import 'package:silent/src/silent_graph.dart';

import 'sp_fakes.dart';

class _Preferences extends Mock implements Preferences {}

// The owner of an instance stored before owners existed is recorded at mount,
// before the user can add a second view in that run.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late GetIt locator;
  late FakeSpBackendConfigRepository configs;

  Future<void> mount(FakeSilentViewScope view) async {
    configs = FakeSpBackendConfigRepository();
    await configs.save(spBackendConfig());
    locator = GetIt.asNewInstance()..allowReassignment = true;
    locator.registerSingleton<Secrets>(
      Secrets(
        authority: unlockedSessionAuthority(),
        scratchDirectory: () async => '/tmp',
      ),
    );
    locator.registerSingleton<Preferences>(_Preferences());
    SilentGraph.setup(
      locator,
      readDefaultFingerprint: (_) async => Ok(testSpOwner),
      viewScope: view,
    );
    // Swapped synchronously, before the scheduled adoption runs.
    locator.registerSingleton<SpBackendConfigRepository>(configs);
    locator.registerSingleton<SpAutoScanRepository>(FakeSpAutoScanRepository());
    await pumpEventQueue();
  }

  tearDown(() => locator.reset());

  test(
    'mount records the owner while the legacy view is the only one',
    () async {
      await mount(FakeSilentViewScope());

      expect(configs.owner, testSpOwner);
    },
  );

  test('mount adopts nothing once a second view exists', () async {
    await mount(FakeSilentViewScope(sole: false));

    expect(configs.owner, isNull);
    expect((await configs.fetch() as Ok).value, spBackendConfig());
    expect(configs.deleteCount, 0);
  });

  test('an unreadable scope at mount leaves the instance untouched', () async {
    await mount(FakeSilentViewScope()..failReads = true);

    expect(configs.owner, isNull);
    expect(configs.deleteCount, 0);
  });
}
