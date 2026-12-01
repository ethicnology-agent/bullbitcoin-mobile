import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';
import 'package:swaps/src/switchable_swap_engine.dart';
import 'package:swaps/swaps.dart';

class _MockStore extends Mock implements SwapStore {}

class _MockBoltz extends Mock implements BoltzSwapRepository {}

class _FakeRestored extends Fake implements RestoredSwap {}

void main() {
  late Directory directory;
  late _MockStore store;
  late _MockBoltz boltz;

  setUpAll(() => registerFallbackValue(_FakeRestored()));

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('swaps-r3-');
    store = _MockStore();
    boltz = _MockBoltz();
    when(() => boltz.updates).thenAnswer((_) => const Stream.empty());
    when(() => boltz.restore()).thenAnswer((_) async => const Ok([]));
    when(() => boltz.rescue(any(), walletId: any(named: 'walletId')))
        .thenAnswer((_) async => const Err(SwapsNotRestorableFailure()));
  });

  tearDown(() => directory.delete(recursive: true));

  Future<SwitchableSwapEngine> engineFor({required bool protected}) async {
    final opened = await openInventoryForTesting(
      directory,
      protected: protected,
    );
    addTearDown(opened.close);
    return SwitchableSwapEngine((
      store: store,
      boltz: boltz,
    ), installationOff: opened.inventory.installationWideStores.off);
  }

  Matcher refused() => isA<Err<Object?, SwapsFailure>>().having(
    (err) => err.failure,
    'failure',
    isA<SwapsInstallationOffFailure>(),
  );

  test('a PIN refuses restore and rescue, before asking the provider, only in '
      'a build with multiple views (R3)', () async {
    final engine = await engineFor(protected: true);

    final restored = await engine.restore();
    final rescued = await engine.rescue(_FakeRestored(), walletId: 'w');

    if (multiViewSupported) {
      expect(restored, refused());
      expect(rescued, refused());
      verifyNever(() => boltz.restore());
      verifyNever(() => boltz.rescue(any(), walletId: any(named: 'walletId')));
    } else {
      expect(restored, isA<Ok<List<RestoredSwap>, SwapsFailure>>());
      expect(rescued, isNot(refused()));
    }
  });

  test('without a PIN restore reaches the provider in every build', () async {
    final engine = await engineFor(protected: false);

    expect(await engine.restore(), isA<Ok<List<RestoredSwap>, SwapsFailure>>());
    verify(() => boltz.restore()).called(1);
  });
}
