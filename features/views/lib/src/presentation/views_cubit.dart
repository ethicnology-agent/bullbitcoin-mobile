import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId, ViewSummary;

import '../domain/usecases/activate_view_usecase.dart';
import '../domain/usecases/delete_view_usecase.dart';
import '../domain/usecases/get_views_usecase.dart';
import '../domain/usecases/list_untested_seeds_usecase.dart';
import '../domain/usecases/list_wallet_units_usecase.dart';
import '../domain/usecases/rename_view_usecase.dart';
import '../domain/usecases/set_view_background_usecase.dart';
import '../domain/usecases/set_view_pin_usecase.dart';
import '../domain/usecases/watch_views_usecase.dart';
import '../domain/views_failure.dart';
import 'views_state.dart';

/// The views, the wallets of the view in use, and the commands on them. It
/// keeps no business rule: the use cases' answer is the truth, and every
/// command ends by reading it again. A PIN passes through [setPin] to its use
/// case and is never kept.
final class ViewsCubit extends Cubit<ViewsState> {
  final GetViewsUsecase _getViews;
  final ListWalletUnitsUsecase _listWalletUnits;
  final ListUntestedSeedsUsecase _listUntestedSeeds;
  final ActivateViewUsecase _activateView;
  final RenameViewUsecase _renameView;
  final DeleteViewUsecase _deleteView;
  final SetViewBackgroundUsecase _setViewBackground;
  final SetViewPinUsecase _setViewPin;
  final bool _loadWallets;
  late final StreamSubscription<void> _subscription;
  int _walletsGeneration = 0;

  /// With `loadWallets` false, as for the switcher, the wallets are never
  /// read.
  ViewsCubit({
    required this._getViews,
    required WatchViewsUsecase watchViews,
    required this._listWalletUnits,
    required this._listUntestedSeeds,
    required this._activateView,
    required this._renameView,
    required this._deleteView,
    required this._setViewBackground,
    required this._setViewPin,
    this._loadWallets = true,
  }) : super(const ViewsState()) {
    _subscription = watchViews.execute().listen((_) => unawaited(refresh()));
    unawaited(refresh());
  }

  /// Reads the views again and, when this cubit shows them, the wallets of
  /// the view in use. Wallets of the previous view are dropped at once when
  /// the view in use changed, before the new ones arrive.
  Future<void> refresh() async {
    if (isClosed) return;
    _publish(_getViews.execute());
    if (!_loadWallets) return;
    final generation = ++_walletsGeneration;
    final listed = await _listWalletUnits.execute();
    if (isClosed || generation != _walletsGeneration) return;
    switch (listed) {
      case Err(:final failure):
        emit(
          state.copyWith(
            units: () => null,
            unbacked: const <Fingerprint>{},
            readFailure: () => failure,
          ),
        );
      case Ok(value: final units):
        final untested = await _listUntestedSeeds.execute(units);
        if (isClosed || generation != _walletsGeneration) return;
        emit(
          state.copyWith(
            units: () => units,
            unbacked: switch (untested) {
              Ok(:final value) => value,
              Err() => const <Fingerprint>{},
            },
            readFailure: () => switch (untested) {
              Err(:final failure) => failure,
              Ok() => null,
            },
          ),
        );
    }
  }

  /// Publishes [current]. When the view in use changed, the wallets of the
  /// previous one are dropped at once and every read started before the
  /// switch is ignored when it answers. Returns whether it changed.
  bool _publish(({List<ViewSummary> views, ViewId? active}) current) {
    final switched = current.active != state.active;
    if (switched) _walletsGeneration++;
    emit(
      state.copyWith(
        views: current.views,
        active: () => current.active,
        units: switched ? () => null : null,
        unbacked: switched ? const <Fingerprint>{} : null,
        readFailure: switched ? () => null : null,
      ),
    );
    return switched;
  }

  Future<bool> activate(ViewId id) => _command(() => _activateView.execute(id));

  Future<bool> rename(ViewId id, String name) =>
      _command(() => _renameView.execute(id, name));

  Future<bool> delete(ViewId id) => _command(() => _deleteView.execute(id));

  Future<bool> setBackground(bool enabled) =>
      _command(() => _setViewBackground.execute(enabled));

  /// "Use a different PIN" for [id]. The PIN goes straight to the use case
  /// and is not kept.
  Future<bool> setPin(ViewId id, {required String pin}) =>
      _command(() => _setViewPin.execute(id, pin: pin));

  void dismissFailure() => emit(state.copyWith(failure: () => null));

  Future<bool> _command(
    Future<Result<Object?, ViewsFailure>> Function() run,
  ) async {
    if (state.busy) return false;
    emit(state.copyWith(busy: true, failure: () => null));
    final result = await run();
    if (isClosed) return result is Ok;
    final switched = _publish(_getViews.execute());
    emit(
      state.copyWith(
        busy: false,
        failure: () => switch (result) {
          Err(:final failure) => failure,
          Ok() => null,
        },
      ),
    );
    if (switched && _loadWallets) unawaited(refresh());
    return result is Ok;
  }

  @override
  Future<void> close() async {
    await _subscription.cancel();
    return super.close();
  }
}
