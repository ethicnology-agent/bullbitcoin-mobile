import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:views/src/domain/entities/view_pin_plan.dart';
import 'package:views/src/domain/entities/view_selection.dart';
import 'package:views/src/domain/entities/wallet_unit.dart';
import 'package:views/src/domain/usecases/create_view_usecase.dart';
import 'package:views/src/domain/usecases/find_unbacked_seeds_usecase.dart';
import 'package:views/src/domain/views_failure.dart';
import 'package:views/src/presentation/create_view_cubit.dart';
import 'package:views/src/presentation/create_view_state.dart';

import 'support/fake_views_port.dart';

const _current = '7391';
const _newPin = '5824';
const _other = '6047';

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
      for (final pin in [_current, _newPin, _other]) {
        expect(text, isNot(contains(pin)));
      }
    }
  }

  setUp(() => port = FakeViewsPort());

  test('cancelling at any step writes nothing', () async {
    port.unbacked = [seedA];
    final flow = cubit()..setProtect(true);
    await flow.proceed('Everyday');
    expect(flow.state.step, CreateViewStep.backup);
    expect(flow.back(), isTrue);
    expect(flow.state.step, CreateViewStep.form);
    expect(flow.back(), isFalse);
    port.unbacked = const [];
    await flow.proceed('Everyday');
    expect(flow.state.step, CreateViewStep.newPins);
    expect(flow.back(), isTrue);
    await flow.close();
    expect(port.calls.where((call) => call.startsWith('create')), isEmpty);
  });

  test('a PIN over an untested seed reaches the backup step with exactly the '
      'seeds the inventory listed', () async {
    port.unbacked = [seedB];
    final flow = cubit()..setProtect(true);
    await flow.proceed('Everyday');
    expect(flow.state.step, CreateViewStep.backup);
    expect(flow.state.missing, [seedB]);
    expect(port.calls.single, 'unbacked:${seedA.hex}:true');
    await flow.continueAfterBackup();
    expect(flow.state.step, CreateViewStep.backup);
    port.unbacked = const [];
    await flow.recheckBackups();
    await flow.continueAfterBackup();
    expect(flow.state.step, CreateViewStep.newPins);
    await flow.close();
  });

  test(
    'without a PIN the view is created at once, with its selection',
    () async {
      final flow = cubit();
      await flow.proceed('  Everyday ');
      expect(flow.state.step, CreateViewStep.done);
      expect(port.calls.last, 'create:Everyday:${seedA.hex}:w4:none():-');
      await flow.close();
    },
  );

  test('the first PIN protects every view and carries the selection', () async {
    final flow = cubit()..setProtect(true);
    await flow.proceed('Everyday');
    await flow.submit(pins: [_newPin]);
    expect(flow.state.step, CreateViewStep.done);
    expect(
      port.calls.last,
      'create:Everyday:${seedA.hex}:w4:everyView($_newPin):-',
    );
    expectNoPin(flow);
    await flow.close();
  });

  test('a different first PIN asks the PIN of the existing views first', () {
    expect(
      ViewPinPlan.of(protectedNow: false, protect: true, different: true),
      ViewPinPlan.split,
    );
    expect(ViewPinPlan.split.newPins, 2);
    expect(ViewPinPlan.split.asksCurrentPin, isFalse);
  });

  test('a PIN of its own asks the current PIN first and passes it straight '
      'to the command, never keeping it', () async {
    final flow = cubit(protectedNow: true)..setDifferent(true);
    await flow.proceed('Decoy');
    expect(flow.state.step, CreateViewStep.currentPin);
    flow.currentPinEntered();
    expect(flow.state.step, CreateViewStep.newPins);
    await flow.submit(pins: [_newPin], currentPin: _current);
    expect(
      port.calls.last,
      'create:Decoy:${seedA.hex}:w4:own($_newPin):$_current',
    );
    expectNoPin(flow);
    await flow.close();
  });

  test('a refused current PIN returns to its step and keeps no PIN', () async {
    final flow = cubit(protectedNow: true)..setDifferent(true);
    await flow.proceed('Decoy');
    flow.currentPinEntered();
    port.refuseNext = const ViewsPinRefusedFailure();
    await flow.submit(pins: [_newPin], currentPin: _other);
    expect(flow.state.step, CreateViewStep.currentPin);
    expect(flow.state.failure, isA<ViewsPinRefusedFailure>());
    expectNoPin(flow);
    await flow.close();
  });

  test(
    'a PIN of its own without the current PIN never reaches the port',
    () async {
      final result = await CreateViewUsecase(port).execute(
        name: 'Decoy',
        selection: firstSeedAndWatchOnly(),
        plan: ViewPinPlan.own,
        pins: const [_newPin],
      );
      expect(
        (result as Err<Object?, ViewsFailure>).failure,
        isA<ViewsPinRefusedFailure>(),
      );
      expect(port.calls, isEmpty);
    },
  );

  test('inheriting a PIN needs no PIN entry', () async {
    final flow = cubit(protectedNow: true);
    await flow.proceed('Work');
    expect(flow.state.step, CreateViewStep.done);
    expect(port.calls.last, 'create:Work:${seedA.hex}:w4:inherit():-');
    await flow.close();
  });
}
