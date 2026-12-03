import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:views/src/domain/entities/new_view_protection.dart';
import 'package:views/src/domain/entities/view_selection.dart';
import 'package:views/src/domain/entities/wallet_unit.dart';
import 'package:views/src/domain/usecases/create_view_usecase.dart';
import 'package:views/src/domain/usecases/find_unbacked_seeds_usecase.dart';
import 'package:views/src/domain/views_failure.dart';
import 'package:views/src/presentation/create_view_cubit.dart';
import 'package:views/src/presentation/create_view_state.dart';

import 'support/fake_views_port.dart';

const _pin = '582413';
const _other = '604719';

void main() {
  late FakeViewsPort port;
  late List<CreateViewState> states;

  ViewSelection firstSeedAndWatchOnly() {
    final units = WalletUnit.group(port.walletList);
    return ViewSelection([units[0], units[2]]);
  }

  CreateViewCubit cubit({bool protectedNow = false}) {
    final created = CreateViewCubit(
      selection: firstSeedAndWatchOnly(),
      protectedNow: protectedNow,
      createView: CreateViewUsecase(port),
      findUnbackedSeeds: FindUnbackedSeedsUsecase(port),
    );
    states = [created.state];
    created.stream.listen(states.add);
    return created;
  }

  /// No state, emitted or current, carries a PIN in any form.
  void expectNoPin(CreateViewCubit cubit) {
    for (final state in [...states, cubit.state]) {
      final text = state.toString();
      for (final pin in [_pin, _other]) {
        expect(text, isNot(contains(pin)));
      }
    }
  }

  setUp(() => port = FakeViewsPort());

  test('cancelling at any step writes nothing', () async {
    port.unbackedSeeds = [seedA];
    final flow = cubit()..setProtect(true);
    await flow.proceed('Everyday');
    expect(flow.state.step, CreateViewStep.backup);
    expect(flow.back(), isTrue);
    expect(flow.state.step, CreateViewStep.form);
    expect(flow.back(), isFalse);
    port.unbackedSeeds = const [];
    await flow.proceed('Everyday');
    expect(flow.state.step, CreateViewStep.newPins);
    expect(flow.back(), isTrue);
    expect(flow.state.step, CreateViewStep.form);
    await flow.close();
    expect(port.calls.where((call) => call.startsWith('create')), isEmpty);
  });

  test('the first PIN checks the backups of every view and lists exactly '
      'what the inventory answered', () async {
    port.unbackedSeeds = [seedB];
    final flow = cubit()..setProtect(true);
    await flow.proceed('Everyday');
    expect(flow.state.step, CreateViewStep.backup);
    expect(flow.state.missing, [seedB]);
    expect(port.calls.single, 'unbacked:${seedA.hex}:true');
    await flow.continueAfterBackup();
    expect(flow.state.step, CreateViewStep.backup);
    port.unbackedSeeds = const [];
    await flow.recheckBackups();
    await flow.continueAfterBackup();
    expect(flow.state.step, CreateViewStep.newPins);
    await flow.close();
  });

  test('without any PIN the view is created at once, with its selection and '
      'no backup check', () async {
    port.unbackedSeeds = [seedA];
    final flow = cubit();
    await flow.proceed('  Everyday ');
    expect(flow.state.step, CreateViewStep.done);
    expect(port.calls, ['create:Everyday:${seedA.hex}:w4:inherit()']);
    await flow.close();
  });

  test('an empty name is refused before anything is read', () async {
    final flow = cubit();
    await flow.proceed('   ');
    expect(flow.state.failure, isA<ViewsInvalidNameFailure>());
    expect(port.calls, isEmpty);
    await flow.close();
  });

  test('the first PIN protects every view and carries the selection', () async {
    final flow = cubit()..setProtect(true);
    await flow.proceed('Everyday');
    await flow.submit(pins: [_pin]);
    expect(flow.state.step, CreateViewStep.done);
    expect(port.calls.last, 'create:Everyday:${seedA.hex}:w4:everyView($_pin)');
    expectNoPin(flow);
    await flow.close();
  });

  test(
    'a different first PIN asks the PIN of the existing views first',
    () async {
      final flow = cubit()
        ..setProtect(true)
        ..setDifferent(true);
      expect(flow.state.plan, ViewPinPlan.split);
      expect(flow.state.plan.newPins, 2);
      await flow.proceed('Decoy');
      await flow.submit(pins: [_pin, _other]);
      expect(
        port.calls.last,
        'create:Decoy:${seedA.hex}:w4:split($_pin,$_other)',
      );
      expectNoPin(flow);
      await flow.close();
    },
  );

  test('a PIN of its own needs no current PIN and checks only the seeds of '
      'the new view', () async {
    final flow = cubit(protectedNow: true)..setDifferent(true);
    await flow.proceed('Decoy');
    expect(port.calls.single, 'unbacked:${seedA.hex}:false');
    expect(flow.state.step, CreateViewStep.newPins);
    await flow.submit(pins: [_pin]);
    expect(port.calls.last, 'create:Decoy:${seedA.hex}:w4:own($_pin)');
    expectNoPin(flow);
    await flow.close();
  });

  for (final refusal in <ViewsFailure>[
    const ViewsPinRefusedFailure(),
    const ViewsPinCooldownFailure(Duration(minutes: 2)),
  ]) {
    test(
      '${refusal.runtimeType} returns to the PIN choice and keeps no PIN',
      () async {
        final flow = cubit(protectedNow: true)..setDifferent(true);
        await flow.proceed('Decoy');
        port.refuseNext = refusal;
        await flow.submit(pins: [_pin]);
        expect(flow.state.step, CreateViewStep.newPins);
        expect(flow.state.failure, refusal);
        expectNoPin(flow);
        await flow.close();
      },
    );
  }

  test('a backup missing at write time returns to the backup check', () async {
    final flow = cubit()..setProtect(true);
    await flow.proceed('Everyday');
    port.refuseNext = ViewsBackupRequiredFailure([seedA]);
    await flow.submit(pins: [_pin]);
    expect(flow.state.step, CreateViewStep.backup);
    expect(flow.state.missing, [seedA]);
    await flow.close();
  });

  test('an unexpected failure returns to the form, visible', () async {
    final flow = cubit(protectedNow: true);
    port.refuseNext = const ViewsUnexpectedFailure();
    await flow.proceed('Work');
    expect(flow.state.step, CreateViewStep.form);
    expect(flow.state.failure, isA<ViewsUnexpectedFailure>());
    await flow.close();
  });

  test('PINs that do not fit the plan never reach the port', () async {
    final flow = cubit()..setProtect(true);
    await flow.proceed('Everyday');
    await flow.submit(pins: [_pin, _other]);
    expect(flow.state.failure, isA<ViewsUnexpectedFailure>());
    expect(port.calls.where((call) => call.startsWith('create')), isEmpty);
    await flow.close();
  });

  test('inheriting a PIN needs no PIN entry', () async {
    final flow = cubit(protectedNow: true);
    await flow.proceed('Work');
    expect(flow.state.step, CreateViewStep.done);
    expect(port.calls.last, 'create:Work:${seedA.hex}:w4:inherit()');
    await flow.close();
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

  test('the plan follows the PIN choices', () {
    expect(
      ViewPinPlan.of(protectedNow: false, protect: false, different: true),
      ViewPinPlan.none,
    );
    expect(
      ViewPinPlan.of(protectedNow: false, protect: true, different: false),
      ViewPinPlan.everyView,
    );
    expect(
      ViewPinPlan.of(protectedNow: true, protect: false, different: false),
      ViewPinPlan.inherit,
    );
    expect(
      ViewPinPlan.of(protectedNow: true, protect: false, different: true),
      ViewPinPlan.own,
    );
    expect(ViewPinPlan.inherit.protection(const [_pin]), isNull);
  });

  test('seeds of the new view only, unless the first PIN protects every '
      'view', () async {
    final selection = firstSeedAndWatchOnly();
    final find = FindUnbackedSeedsUsecase(port);
    port.unbackedSeeds = [seedA, seedB];
    final own = await find.execute(
      selection,
      everyView: false,
      protected: true,
    );
    expect((own as Ok<List<Fingerprint>, ViewsFailure>).value, [seedA]);
    final every = await find.execute(
      selection,
      everyView: true,
      protected: true,
    );
    expect((every as Ok<List<Fingerprint>, ViewsFailure>).value, [
      seedA,
      seedB,
    ]);
  });
}
