import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId;

import '../domain/entities/wallet_unit.dart';
import '../domain/usecases/activate_view_usecase.dart';
import '../domain/usecases/delete_view_usecase.dart';
import '../domain/usecases/find_unbacked_seeds_usecase.dart';
import '../domain/usecases/get_views_usecase.dart';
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
  final FindUnbackedSeedsUsecase _findUnbackedSeeds;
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
    required this._findUnbackedSeeds,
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
  /// the view in use.
  Future<void> refresh() async {
    if (isClosed) return;
    final current = _getViews.execute();
    emit(state.copyWith(views: current.views, active: () => current.active));
    if (!_loadWallets) return;
    final generation = ++_walletsGeneration;
    final listed = await _listWalletUnits.execute();
    if (isClosed || generation != _walletsGeneration) return;
    final units = switch (listed) {
      Ok(:final value) => value,
      Err() => const <WalletUnit>[],
    };
    final seeds = {
      for (final unit in units)
        if (unit is SeedUnit) unit.secret,
    };
    var unbacked = <Fingerprint>{};
    if (seeds.isNotEmpty) {
      final missing = await _findUnbackedSeeds.execute(seeds, withPin: true);
      if (isClosed || generation != _walletsGeneration) return;
      if (missing case Ok(:final value)) {
        unbacked = value.toSet().intersection(seeds);
      }
    }
    emit(
      state.copyWith(
        units: units,
        unbacked: unbacked,
        failure: switch (listed) {
          Err(:final failure) => () => failure,
          Ok() => null,
        },
      ),
    );
  }

  Future<bool> activate(ViewId id) => _command(() => _activateView.execute(id));

  Future<bool> rename(ViewId id, String name) =>
      _command(() => _renameView.execute(id, name));

  Future<bool> delete(ViewId id) => _command(() => _deleteView.execute(id));

  Future<bool> setBackground(bool enabled) =>
      _command(() => _setViewBackground.execute(enabled));

  /// "Use a different PIN" for [id]. Neither PIN is kept: they go straight to
  /// the use case.
  Future<bool> setPin(
    ViewId id, {
    required String pin,
    required String currentPin,
  }) =>
      _command(() => _setViewPin.execute(id, pin: pin, currentPin: currentPin));

  void dismissFailure() => emit(state.copyWith(failure: () => null));

  Future<bool> _command(
    Future<Result<Object?, ViewsFailure>> Function() run,
  ) async {
    if (state.busy) return false;
    emit(state.copyWith(busy: true, failure: () => null));
    final result = await run();
    if (isClosed) return result is Ok;
    final current = _getViews.execute();
    emit(
      state.copyWith(
        views: current.views,
        active: () => current.active,
        busy: false,
        failure: () => switch (result) {
          Err(:final failure) => failure,
          Ok() => null,
        },
      ),
    );
    return result is Ok;
  }

  @override
  Future<void> close() async {
    await _subscription.cancel();
    return super.close();
  }
}
