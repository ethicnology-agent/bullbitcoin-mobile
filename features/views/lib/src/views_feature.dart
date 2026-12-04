import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart' show MaterialPageRoute;
import 'package:secrets/storage.dart' show SecretsInventory;

import 'data/secrets_views_port.dart';
import 'domain/usecases/activate_view_usecase.dart';
import 'domain/usecases/create_view_usecase.dart';
import 'domain/usecases/delete_view_usecase.dart';
import 'domain/usecases/find_unbacked_seeds_usecase.dart';
import 'domain/usecases/get_views_usecase.dart';
import 'domain/usecases/list_untested_seeds_usecase.dart';
import 'domain/usecases/list_wallet_units_usecase.dart';
import 'domain/usecases/rename_view_usecase.dart';
import 'domain/usecases/set_view_background_usecase.dart';
import 'domain/usecases/set_view_pin_usecase.dart';
import 'domain/usecases/watch_views_usecase.dart';
import 'domain/views_port.dart';
import 'presentation/create_view_cubit.dart';
import 'presentation/views_cubit.dart';
import 'ui/create_view_flow.dart';
import 'ui/mirage_screen.dart';
import 'ui/view_switcher.dart';
import 'ui/views_host.dart';

/// The typed route of Mirage, the list of views.
final class ViewsRouteData {
  const ViewsRouteData();

  static const name = 'views';
  static const path = '/views';

  Future<void> push(BuildContext context) => context.pushNamed<void>(name);
}

/// Mounts Mirage with a runtime developer-mode guard.
final class ViewsFeature {
  final ViewsPort _port;

  /// Routes to register in the root router.
  final List<RouteBase> routes;

  ViewsFeature._(this._port, this.routes);

  /// [onBackUp] opens the existing backup test flow, needed before a PIN
  /// protects a seed; [walletTrailing] builds the trailing part of a wallet
  /// row, its balance. Both are optional until the shell lends them.
  factory ViewsFeature.mount({
    required SecretsInventory inventory,
    required Future<bool> Function() developerMode,
    String fallback = '/',
    Future<void> Function(BuildContext context)? onBackUp,
    Widget Function(BuildContext context, String walletId)? walletTrailing,
  }) => ViewsFeature._forPort(
    SecretsViewsPort(inventory),
    developerMode: developerMode,
    fallback: fallback,
    host: ViewsHost(onBackUp: onBackUp, walletTrailing: walletTrailing),
  );

  /// For tests: the same feature over any [ViewsPort].
  @visibleForTesting
  factory ViewsFeature.forPort(
    ViewsPort port, {
    required Future<bool> Function() developerMode,
    String fallback = '/',
    ViewsHost host = const ViewsHost(),
  }) => ViewsFeature._forPort(
    port,
    developerMode: developerMode,
    fallback: fallback,
    host: host,
  );

  factory ViewsFeature._forPort(
    ViewsPort port, {
    required Future<bool> Function() developerMode,
    String fallback = '/',
    required ViewsHost host,
  }) {
    final routes = <RouteBase>[
      GoRoute(
        name: ViewsRouteData.name,
        path: ViewsRouteData.path,
        redirect: (_, _) async => await developerMode() ? null : fallback,
        builder: (context, state) => BlocProvider(
          create: (_) => viewsCubit(port),
          child: mirageScreen(
            port,
            host: host,
            onBack: () {
              if (context.canPop()) {
                context.pop();
              } else {
                context.go(fallback);
              }
            },
          ),
        ),
      ),
    ];
    return ViewsFeature._(port, routes);
  }

  /// Whether this session opened another view it can switch to.
  bool get canSwitch => _port.views.length >= 2;

  /// The switcher of the view in use, its label and icon drawn in [color],
  /// the theme token of the surface it sits on.
  Widget switcher({Color? color}) {
    final port = _port;
    return BlocProvider(
      create: (_) => viewsCubit(port, loadWallets: false),
      child: ViewSwitcher(color: color),
    );
  }
}

/// The Mirage screen over [port], opening the creation flow on its own
/// route. Its [ViewsCubit] comes from the enclosing provider.
@visibleForTesting
Widget mirageScreen(
  ViewsPort port, {
  required ViewsHost host,
  required VoidCallback onBack,
}) => MirageScreen(
  onBack: onBack,
  host: host,
  onCreate: (context, selection, {required source, required openedViews}) =>
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => CreateViewFlow(
            selection: selection,
            sourceName: source.name,
            openedViews: openedViews,
            host: host,
            createCubit: () => CreateViewCubit(
              selection: selection,
              protectedNow: source.isProtected,
              createView: CreateViewUsecase(port),
              findUnbackedSeeds: FindUnbackedSeedsUsecase(port),
            ),
          ),
        ),
      ),
);

/// The cubit of the views over [port].
@visibleForTesting
ViewsCubit viewsCubit(ViewsPort port, {bool loadWallets = true}) => ViewsCubit(
  getViews: GetViewsUsecase(port),
  watchViews: WatchViewsUsecase(port),
  listWalletUnits: ListWalletUnitsUsecase(port),
  listUntestedSeeds: ListUntestedSeedsUsecase(port),
  activateView: ActivateViewUsecase(port),
  renameView: RenameViewUsecase(port),
  deleteView: DeleteViewUsecase(port),
  setViewBackground: SetViewBackgroundUsecase(port),
  setViewPin: SetViewPinUsecase(port),
  loadWallets: loadWallets,
);
