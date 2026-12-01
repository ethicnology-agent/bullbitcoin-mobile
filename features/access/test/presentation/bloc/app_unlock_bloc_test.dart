import 'package:primitives/primitives.dart';
import 'package:access/src/domain/access_failure.dart';
import 'package:access/src/domain/entities/unlock_attempt.dart';
import 'package:access/src/domain/usecases/attempt_unlock_with_pin_code_usecase.dart';
import 'package:access/src/domain/usecases/check_pin_code_exists_usecase.dart';
import 'package:access/src/domain/usecases/get_latest_unlock_attempt_usecase.dart';
import 'package:access/src/presentation/bloc/app_unlock_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockCheckPinCodeExistsUsecase extends Mock
    implements CheckPinCodeExistsUsecase {}

class MockGetLatestUnlockAttemptUsecase extends Mock
    implements GetLatestUnlockAttemptUsecase {}

class MockAttemptUnlockWithPinCodeUsecase extends Mock
    implements AttemptUnlockWithPinCodeUsecase {}

void main() {
  test('emits failure when the keychain is locked', () async {
    final checkPinCodeExists = MockCheckPinCodeExistsUsecase();
    when(
      () => checkPinCodeExists.execute(),
    ).thenAnswer((_) async => const Err(AccessUnlockKeychainLockedFailure()));
    final bloc = AppUnlockBloc(
      checkPinCodeExistsUsecase: checkPinCodeExists,
      getLatestUnlockAttemptUsecase: MockGetLatestUnlockAttemptUsecase(),
      attemptUnlockWithPinCodeUsecase: MockAttemptUnlockWithPinCodeUsecase(),
    );
    addTearDown(bloc.close);

    bloc.add(const AppUnlockStarted());
    await bloc.stream.firstWhere(
      (state) => state.status == AppUnlockStatus.failure,
    );

    expect(bloc.state.failure, isA<AccessUnlockKeychainLockedFailure>());
  });

  test('a verified PIN is not kept in the state', () async {
    final exists = MockCheckPinCodeExistsUsecase();
    final latest = MockGetLatestUnlockAttemptUsecase();
    final attempt = MockAttemptUnlockWithPinCodeUsecase();
    when(() => exists.execute()).thenAnswer((_) async => const Ok(true));
    when(() => latest.execute()).thenAnswer(
      (_) async =>
          Ok(UnlockAttempt(success: false, failedAttempts: 0, timeout: 0)),
    );
    when(() => attempt.execute('4826')).thenAnswer(
      (_) async =>
          Ok(UnlockAttempt(success: true, failedAttempts: 0, timeout: 0)),
    );
    final bloc = AppUnlockBloc(
      checkPinCodeExistsUsecase: exists,
      getLatestUnlockAttemptUsecase: latest,
      attemptUnlockWithPinCodeUsecase: attempt,
    );
    addTearDown(bloc.close);
    bloc.add(const AppUnlockStarted());
    await bloc.stream.firstWhere(
      (state) => state.status == AppUnlockStatus.inProgress,
    );
    for (final digit in [4, 8, 2, 6]) {
      bloc.add(AppUnlockPinCodeNumberAdded(digit));
    }
    bloc.add(const AppUnlockSubmitted());
    await bloc.stream.firstWhere(
      (state) => state.status == AppUnlockStatus.success,
    );
    expect(bloc.state.pinCode, isEmpty);
    expect(bloc.state.toString(), isNot(contains('4826')));
  });
}
