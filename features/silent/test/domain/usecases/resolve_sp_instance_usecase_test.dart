import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/entities/sp_instance.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/usecases/resolve_sp_instance_usecase.dart';

import '../../sp_fakes.dart';

void main() {
  final other = Fingerprint('0badc0de');
  late FakeSpBackendConfigRepository configs;
  late FakeSilentViewScope view;
  late Result<Fingerprint?, Failure> defaultRead;

  ResolveSpInstanceUsecase build() => resolveSpInstances(
    configs,
    view: view,
    readDefaultFingerprint: (_) async => defaultRead,
  );

  setUp(() {
    configs = FakeSpBackendConfigRepository();
    view = FakeSilentViewScope();
    defaultRead = Ok(testSpOwner);
  });

  Future<SpInstance> resolved() async =>
      (await build().execute() as Ok<SpInstance, SilentFailure>).value;

  test('nothing stored is absent', () async {
    expect(await resolved(), isA<SpInstanceAbsent>());
  });

  group('owned instance', () {
    setUp(() async {
      await configs.saveOwned(spBackendConfig(), testSpOwner);
    });

    test('a view holding the owner seed sees it', () async {
      view.seeds = {testSpOwner};

      final instance = await resolved();

      expect(instance, isA<SpInstanceOwned>());
      expect((instance as SpInstanceOwned).owner, testSpOwner);
      expect(instance.visibleConfig, spBackendConfig());
    });

    test(
      'a view without the owner seed sees nothing and changes nothing',
      () async {
        view
          ..seeds = {other}
          ..legacy = false;

        final instance = await resolved();

        expect(instance, isA<SpInstanceHidden>());
        expect(instance.visibleConfig, isNull);
        expect(configs.owner, testSpOwner);
        expect((await configs.fetch() as Ok).value, spBackendConfig());
        expect(configs.deleteCount, 0);
      },
    );

    test('an unreadable view is a failure, never "not set up"', () async {
      view.failReads = true;

      final result = await build().execute();

      expect((result as Err).failure, isA<SilentUnexpected>());
      expect(configs.owner, testSpOwner);
    });
  });

  test('an unreadable store is a failure', () async {
    configs.readShouldFail = true;

    final result = await build().execute();

    expect((result as Err).failure, isA<SilentUnexpected>());
  });

  group('legacy instance without a recorded owner', () {
    setUp(() async {
      await configs.save(spBackendConfig());
    });

    test('the sole legacy view adopts it for its default seed', () async {
      final instance = await resolved();

      expect(instance, isA<SpInstanceOwned>());
      expect((instance as SpInstanceOwned).owner, testSpOwner);
      expect(configs.owner, testSpOwner, reason: 'the owner is persisted');
      expect((await configs.fetch() as Ok).value, spBackendConfig());
    });

    test(
      'once a second view exists, even the legacy view keeps it hidden',
      () async {
        view.sole = false;

        expect(await resolved(), isA<SpInstanceHidden>());
        expect(configs.owner, isNull);
        expect((await configs.fetch() as Ok).value, spBackendConfig());
        expect(configs.deleteCount, 0);
      },
    );

    test(
      'a view created while adopting leaves it ownerless and hidden',
      () async {
        final instances = resolveSpInstances(
          configs,
          view: view,
          readDefaultFingerprint: (_) async {
            view.sole = false;
            return Ok(testSpOwner);
          },
        );

        final result = await instances.execute();

        expect((result as Ok).value, isA<SpInstanceHidden>());
        expect(configs.owner, isNull);
        expect(configs.deleteCount, 0);
      },
    );

    test(
      'a view switch while adopting leaves it ownerless and hidden',
      () async {
        final instances = resolveSpInstances(
          configs,
          view: view,
          readDefaultFingerprint: (_) async {
            configs.invalidateSetUpNow();
            return Ok(testSpOwner);
          },
        );

        final result = await instances.execute();

        expect((result as Ok).value, isA<SpInstanceHidden>());
        expect(configs.owner, isNull);
      },
    );

    test('another view cannot prove its owner: hidden and kept', () async {
      view.legacy = false;

      expect(await resolved(), isA<SpInstanceHidden>());
      expect(configs.owner, isNull);
      expect((await configs.fetch() as Ok).value, spBackendConfig());
      expect(configs.deleteCount, 0);
    });

    test('the legacy view without a default seed keeps it hidden', () async {
      defaultRead = const Ok(null);

      expect(await resolved(), isA<SpInstanceHidden>());
      expect(configs.owner, isNull);
    });

    test(
      'the legacy view no longer holding its default keeps it hidden',
      () async {
        view.seeds = {other};

        expect(await resolved(), isA<SpInstanceHidden>());
        expect(configs.owner, isNull);
      },
    );

    test('an unreadable default is a failure and adopts nothing', () async {
      defaultRead = const Err(SilentUnexpected('default read failed'));

      final result = await build().execute();

      expect((result as Err).failure, isA<SilentUnexpected>());
      expect(configs.owner, isNull);
    });

    test('an unreadable view is a failure and adopts nothing', () async {
      view.failReads = true;

      final result = await build().execute();

      expect((result as Err).failure, isA<SilentUnexpected>());
      expect(configs.owner, isNull);
    });
  });

  group('unreadable record', () {
    setUp(() => configs.failFetch = true);

    test('another view keeps it hidden', () async {
      view.legacy = false;

      expect(await resolved(), isA<SpInstanceHidden>());
      expect(configs.deleteCount, 0);
    });

    test('the legacy view keeps it hidden too', () async {
      expect(await resolved(), isA<SpInstanceHidden>());
      expect(configs.deleteCount, 0);
    });
  });
}
