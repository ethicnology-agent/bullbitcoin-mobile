import 'dart:async';

import 'package:primitives/primitives.dart';
import 'package:access/src/domain/access_failure.dart';
import 'package:access/src/domain/usecases/attempt_unlock_with_pin_code_usecase.dart';
import 'package:access/src/domain/usecases/check_pin_code_exists_usecase.dart';
import 'package:access/src/domain/usecases/get_latest_unlock_attempt_usecase.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:secrets/storage.dart' show PinLength;
import 'package:freezed_annotation/freezed_annotation.dart';

part 'app_unlock_bloc.freezed.dart';
part 'app_unlock_event.dart';
part 'app_unlock_state.dart';

class AppUnlockBloc extends Bloc<AppUnlockEvent, AppUnlockState> {
  AppUnlockBloc({
    required this._checkPinCodeExistsUsecase,
    required this._getLatestUnlockAttemptUsecase,
    required this._attemptUnlockWithPinCodeUsecase,
    int minPinCodeLength = PinLength.unlockMinimum,
    int maxPinCodeLength = PinLength.maximum,
  }) : super(
         AppUnlockState(
           keyboardNumbers: List.generate(10, (i) => i)..shuffle(),
           minPinCodeLength: minPinCodeLength,
           maxPinCodeLength: maxPinCodeLength,
         ),
       ) {
    on<AppUnlockStarted>(_onStarted);
    on<AppUnlockEntryEdited>(_onEntryEdited);
    on<AppUnlockSubmitted>(_onSubmitted);
    on<AppUnlockCountdownTick>(_onCountdownTick);
  }

  final CheckPinCodeExistsUsecase _checkPinCodeExistsUsecase;
  final GetLatestUnlockAttemptUsecase _getLatestUnlockAttemptUsecase;
  final AttemptUnlockWithPinCodeUsecase _attemptUnlockWithPinCodeUsecase;

  Future<void> _onStarted(
    AppUnlockStarted event,
    Emitter<AppUnlockState> emit,
  ) async {
    switch (await _checkPinCodeExistsUsecase.execute()) {
      case Err(:final failure):
        emit(state.copyWith(status: AppUnlockStatus.failure, failure: failure));
      case Ok(:final value) when !value:
        // No pin code exists, go directly to success state since no pin is required
        emit(state.copyWith(status: AppUnlockStatus.success));
      case Ok():
        final timeoutSeconds = switch (await _getLatestUnlockAttemptUsecase
            .execute()) {
          Ok(:final value) => value.timeout,
          Err() => 0,
        };
        emit(
          state.copyWith(
            status: AppUnlockStatus.inProgress,
            timeoutSeconds: timeoutSeconds,
          ),
        );
    }
  }

  void _onEntryEdited(
    AppUnlockEntryEdited event,
    Emitter<AppUnlockState> emit,
  ) {
    if (state.showError) emit(state.copyWith(showError: false));
  }

  Future<void> _onSubmitted(
    AppUnlockSubmitted event,
    Emitter<AppUnlockState> emit,
  ) async {
    // The inventory enforces the cooldown independently of the UI gate.
    if (!state.canSubmit(event.pin.length)) return;
    emit(state.copyWith(isVerifying: true));
    switch (await _attemptUnlockWithPinCodeUsecase.execute(event.pin)) {
      case Err(:final failure):
        emit(
          state.copyWith(
            status: AppUnlockStatus.failure,
            isVerifying: false,
            failure: failure,
          ),
        );
      case Ok(:final value):
        emit(
          state.copyWith(
            status: value.success
                ? AppUnlockStatus.success
                : AppUnlockStatus.inProgress,
            isVerifying: false,
            timeoutSeconds: value.timeout,
            showError: !value.success,
          ),
        );
    }
  }

  void _onCountdownTick(
    AppUnlockCountdownTick event,
    Emitter<AppUnlockState> emit,
  ) {
    if (state.timeoutSeconds > 0) {
      emit(state.copyWith(timeoutSeconds: state.timeoutSeconds - 1));
    }
  }
}
