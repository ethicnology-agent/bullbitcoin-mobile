import 'dart:io';

import 'package:access/src/domain/usecases/check_pin_backup_usecase.dart';
import 'package:access/src/domain/usecases/delete_pin_code_usecase.dart';
import 'package:access/src/domain/usecases/is_pin_code_set_usecase.dart';
import 'package:access/src/domain/usecases/set_pin_code_usecase.dart';
import 'package:access/src/presentation/bloc/pin_code_setting_bloc.dart';
import 'package:access/src/ui/pin_setting_commands.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:primitives/primitives.dart';

class _Set extends Mock implements SetPinCodeUsecase {}

class _Delete extends Mock implements DeletePinCodeUsecase {}

class _IsSet extends Mock implements IsPinCodeSetUsecase {}

class _Backup extends Mock implements CheckPinBackupUsecase {}

void main() {
  test('the verified PIN reaches the removal of the bloc the commands were '
      'built with, through a command that takes no recipient and never '
      'returns it', () async {
    final delete = _Delete();
    final isSet = _IsSet();
    when(() => delete.execute(currentPin: any(named: 'currentPin')))
        .thenAnswer((_) async => const Ok(null));
    when(() => isSet.execute()).thenAnswer((_) async => const Ok(true));
    final bloc = PinCodeSettingBloc(
      setPinCodeUsecase: _Set(),
      deletePinCodeUsecase: delete,
      isPinCodeSetUsecase: isSet,
      checkBackupUsecase: _Backup(),
      lockChanges: const Stream<bool>.empty(),
    );
    addTearDown(bloc.close);
    await bloc.stream.firstWhere(
      (s) => s.status == PinCodeSettingStatus.unlock,
    );
    final commands = PinSettingCommands(bloc, () => '1234');
    expect(commands.toString(), isNot(contains('1234')));
    expect(
      const PinCodeDelete(currentPin: '1234').toString(),
      isNot(contains('1234')),
    );
    commands.remove();
    await untilCalled(() => delete.execute(currentPin: '1234'));
    verify(() => delete.execute(currentPin: '1234')).called(1);
  });

  test('no member of the commands or the events exposes a PIN', () {
    for (final path in [
      'lib/src/ui/pin_setting_commands.dart',
      'lib/src/presentation/bloc/pin_code_setting_event.dart',
    ]) {
      final source = File(path).readAsStringSync();
      expect(
        RegExp(r'String\??\s+get\s|final String\?? [a-z]\w*;').hasMatch(source),
        isFalse,
        reason: '$path must keep the PIN private',
      );
    }
  });
}
