import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId;

import '../domain/entities/view_pin_plan.dart';
import '../domain/entities/view_selection.dart';
import '../domain/usecases/activate_view_usecase.dart';
import '../domain/usecases/create_view_usecase.dart';
import '../domain/usecases/delete_view_usecase.dart';
import '../domain/usecases/get_views_usecase.dart';
import '../domain/usecases/rename_view_usecase.dart';
import '../domain/usecases/set_view_background_usecase.dart';
import '../domain/usecases/watch_views_usecase.dart';
import '../domain/views_failure.dart';
import 'views_state.dart';

/// The list of views and its commands. It keeps no business rule: the use
/// cases' answer is the truth, and every command ends by reading it again.
final class ViewsCubit extends Cubit<ViewsState> {
  final GetViewsUsecase _getViews;
  final ActivateViewUsecase _activateView;
  final CreateViewUsecase _createView;
  final RenameViewUsecase _renameView;
  final DeleteViewUsecase _deleteView;
  final SetViewBackgroundUsecase _setViewBackground;
  late final StreamSubscription<void> _subscription;

  ViewsCubit({
    required this._getViews,
    required WatchViewsUsecase watchViews,
    required this._activateView,
    required this._createView,
    required this._renameView,
    required this._deleteView,
    required this._setViewBackground,
  }) : super(const ViewsState()) {
    _subscription = watchViews.execute().listen((_) => _refresh());
    _refresh();
  }

  void _refresh() {
    if (isClosed) return;
    final current = _getViews.execute();
    emit(state.copyWith(views: current.views, active: current.active));
  }

  Future<void> activate(ViewId id) => _command(() => _activateView.execute(id));

  Future<void> create(String name) => _command(
    () => _createView.execute(
      name: name,
      selection: ViewSelection(const []),
      plan: ViewPinPlan.inherit,
    ),
  );

  Future<void> rename(ViewId id, String name) =>
      _command(() => _renameView.execute(id, name));

  Future<void> delete(ViewId id) => _command(() => _deleteView.execute(id));

  Future<void> setBackground(bool enabled) =>
      _command(() => _setViewBackground.execute(enabled));

  void dismissFailure() => emit(state.copyWith(failure: () => null));

  Future<void> _command(
    Future<Result<Object?, ViewsFailure>> Function() run,
  ) async {
    if (state.busy) return;
    emit(state.copyWith(busy: true, failure: () => null));
    final result = await run();
    if (isClosed) return;
    final current = _getViews.execute();
    emit(
      state.copyWith(
        views: current.views,
        active: current.active,
        busy: false,
        failure: () => switch (result) {
          Err(:final failure) => failure,
          Ok() => null,
        },
      ),
    );
  }

  @override
  Future<void> close() async {
    await _subscription.cancel();
    return super.close();
  }
}
