import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:views/src/domain/entities/new_view_protection.dart';
import 'package:views/src/domain/entities/view_pin_plan.dart';
import 'package:views/src/domain/entities/view_selection.dart';
import 'package:views/src/domain/entities/wallet_unit.dart';
import 'package:views/src/domain/usecases/create_view_usecase.dart';
import 'package:views/src/domain/usecases/find_unbacked_seeds_usecase.dart';
import 'package:views/src/domain/views_failure.dart';

import 'support/fake_views_port.dart';

const _pin = '582413';
const _other = '604719';

void main() {
  late FakeViewsPort port;

  ViewSelection firstSeedAndWatchOnly() {
    final units = WalletUnit.group(port.walletList);
    return ViewSelection([units[0], units[2]]);
  }

  setUp(() => port = FakeViewsPort());

  test('protection is all or none: the first PIN covers every view, then a '
      'new view inherits unless it asks for its own', () {
    ViewPinPlan plan(bool protectedNow, bool protect, bool different) =>
        ViewPinPlan.of(
          protectedNow: protectedNow,
          protect: protect,
          different: different,
        );
    expect(plan(false, false, true), ViewPinPlan.none);
    expect(plan(false, true, false), ViewPinPlan.everyView);
    expect(plan(false, true, true), ViewPinPlan.split);
    expect(plan(true, false, false), ViewPinPlan.inherit);
    expect(plan(true, true, false), ViewPinPlan.inherit);
    expect(plan(true, false, true), ViewPinPlan.own);
  });

  test('the PIN of the existing views is asked before the new view one', () {
    expect(ViewPinPlan.split.pinTargets, [
      PinTarget.existingViews,
      PinTarget.newView,
    ]);
    expect(ViewPinPlan.everyView.pinTargets, [PinTarget.existingViews]);
    expect(ViewPinPlan.own.pinTargets, [PinTarget.newView]);
    expect(ViewPinPlan.inherit.pinTargets, isEmpty);
    expect(ViewPinPlan.none.pinTargets, isEmpty);
  });

  test('each plan builds its protection from PINs in that order, and '
      'nothing from PINs that do not fit', () {
    expect(ViewPinPlan.none.protection(const []), isA<InheritedPin>());
    expect(ViewPinPlan.inherit.protection(const []), isA<InheritedPin>());
    expect(
      (ViewPinPlan.everyView.protection(const [_pin]) as EveryViewPin).pin,
      _pin,
    );
    final split =
        ViewPinPlan.split.protection(const [_pin, _other]) as SplitPins;
    expect((split.everyView, split.own), (_pin, _other));
    expect((ViewPinPlan.own.protection(const [_pin]) as OwnPin).pin, _pin);
    expect(ViewPinPlan.inherit.protection(const [_pin]), isNull);
    expect(ViewPinPlan.everyView.protection(const []), isNull);
    expect(ViewPinPlan.split.protection(const [_pin]), isNull);
  });

  test('a protection never prints its PINs', () {
    for (final protection in [
      const NewViewProtection.everyView(_pin),
      const NewViewProtection.split(everyView: _pin, own: _other),
      const NewViewProtection.own(_pin),
    ]) {
      expect(protection.toString(), isNot(contains(_pin)));
      expect(protection.toString(), isNot(contains(_other)));
    }
  });

  test('backups: none without a PIN, the new view seeds for its own or an '
      'inherited PIN, every view with the first PIN', () async {
    final selection = firstSeedAndWatchOnly();
    final find = FindUnbackedSeedsUsecase(port);
    port.unbackedSeeds = [seedA, seedB];
    Future<List<Fingerprint>> missing(ViewPinPlan plan) async =>
        switch (await find.execute(selection, plan: plan)) {
          Ok(:final value) => value,
          Err() => throw StateError('unexpected failure'),
        };
    expect(await missing(ViewPinPlan.none), isEmpty);
    expect(await missing(ViewPinPlan.own), [seedA]);
    expect(await missing(ViewPinPlan.inherit), [seedA]);
    expect(await missing(ViewPinPlan.everyView), [seedA, seedB]);
    expect(port.calls, [
      'unbacked:${seedA.hex}:false',
      'unbacked:${seedA.hex}:false',
      'unbacked:${seedA.hex}:true',
    ]);
  });

  test('a creation with PINs that do not fit its plan never reaches the '
      'port', () async {
    final result = await CreateViewUsecase(port).execute(
      name: 'Decoy',
      selection: firstSeedAndWatchOnly(),
      plan: ViewPinPlan.own,
    );
    expect(
      (result as Err<Object?, ViewsFailure>).failure,
      isA<ViewsUnexpectedFailure>(),
    );
    expect(port.calls, isEmpty);
  });
}
