import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:primitives/primitives.dart';

import '../domain/entities/view_selection.dart';
import '../domain/usecases/create_view_usecase.dart';
import '../domain/usecases/find_unbacked_seeds_usecase.dart';
import '../domain/views_failure.dart';
import 'create_view_state.dart';

/// The steps of the creation of a view. Nothing is written before [submit]:
/// leaving at any earlier step changes nothing. The PINs reach [submit] as
/// arguments from the flow that asked them and go straight to the use case;
/// the state never holds one.
final class CreateViewCubit extends Cubit<CreateViewState> {
  final ViewSelection selection;
  final CreateViewUsecase _createView;
  final FindUnbackedSeedsUsecase _findUnbackedSeeds;

  CreateViewCubit({
    required this.selection,
    required bool protectedNow,
    required this._createView,
    required this._findUnbackedSeeds,
  }) : super(CreateViewState(protectedNow: protectedNow));

  void setProtect(bool protect) => emit(
    state.copyWith(
      protect: protect,
      different: protect && state.different,
      failure: () => null,
    ),
  );

  void setDifferent(bool different) =>
      emit(state.copyWith(different: different, failure: () => null));

  /// Leaves the form: checks the backups the PIN needs, then asks the PINs or
  /// creates the view when none is needed.
  Future<void> proceed(String name) async {
    if (state.busy) return;
    final clean = name.trim();
    if (clean.isEmpty) {
      emit(state.copyWith(failure: () => const ViewsInvalidNameFailure()));
      return;
    }
    emit(state.copyWith(name: clean, busy: true, failure: () => null));
    final missing = await _missing();
    if (isClosed || missing == null) return;
    if (missing.isNotEmpty) {
      emit(
        state.copyWith(
          step: CreateViewStep.backup,
          missing: missing,
          busy: false,
        ),
      );
      return;
    }
    await _afterBackup();
  }

  /// Reads the backups again, after the user came back from testing one.
  Future<void> recheckBackups() async {
    if (state.busy) return;
    emit(state.copyWith(busy: true, failure: () => null));
    final missing = await _missing();
    if (isClosed || missing == null) return;
    emit(state.copyWith(missing: missing, busy: false));
  }

  /// Leaves the backup step once every listed seed has a tested backup.
  Future<void> continueAfterBackup() async {
    if (state.busy || state.missing.isNotEmpty) return;
    await _afterBackup();
  }

  /// Creates the view with the PINs the flow asked, which are not kept. A
  /// refused PIN returns to the PIN choice, a missing backup to its check.
  Future<void> submit({List<String> pins = const []}) async {
    if (state.busy) return;
    final protection = state.plan.protection(pins);
    if (protection == null) {
      emit(state.copyWith(failure: () => const ViewsUnexpectedFailure()));
      return;
    }
    emit(state.copyWith(busy: true, failure: () => null));
    final result = await _createView.execute(
      name: state.name,
      selection: selection,
      protection: protection,
    );
    if (isClosed) return;
    emit(switch (result) {
      Ok(:final value) => state.copyWith(
        step: CreateViewStep.done,
        busy: false,
        created: () => value,
      ),
      Err(:final failure)
          when failure is ViewsPinRefusedFailure ||
              failure is ViewsPinCooldownFailure =>
        state.copyWith(
          step: CreateViewStep.newPins,
          busy: false,
          failure: () => failure,
        ),
      Err(failure: final ViewsBackupRequiredFailure failure) => state.copyWith(
        step: CreateViewStep.backup,
        missing: failure.missing,
        busy: false,
      ),
      Err(:final failure) => state.copyWith(
        step: CreateViewStep.form,
        busy: false,
        failure: () => failure,
      ),
    });
  }

  /// One step back; false on the form, which the route then closes.
  bool back() {
    if (state.busy) return true;
    final previous = switch (state.step) {
      CreateViewStep.form || CreateViewStep.done => null,
      CreateViewStep.backup || CreateViewStep.newPins => CreateViewStep.form,
    };
    if (previous == null) return false;
    emit(state.copyWith(step: previous, failure: () => null));
    return true;
  }

  Future<List<Fingerprint>?> _missing() async {
    final result = await _findUnbackedSeeds.execute(
      selection,
      everyView: state.plan.protectsEveryView,
      protected: state.plan != ViewPinPlan.none,
    );
    if (isClosed) return null;
    switch (result) {
      case Ok(:final value):
        return value;
      case Err(:final failure):
        emit(state.copyWith(busy: false, failure: () => failure));
        return null;
    }
  }

  Future<void> _afterBackup() async {
    if (state.plan.newPins > 0) {
      emit(state.copyWith(step: CreateViewStep.newPins, busy: false));
    } else {
      emit(state.copyWith(busy: false));
      await submit();
    }
  }
}
