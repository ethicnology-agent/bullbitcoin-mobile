import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart' show MaterialPageRoute;
import 'package:secrets/storage.dart' show SecretsInventory, multiViewSupported;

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
import 'views_l10n.dart';

/// The typed route of Mirage, the list of views.
final class ViewsRouteData {
  const ViewsRouteData();

  static const name = 'views';
  static const path = '/views';

  Future<void> push(BuildContext context) => context.pushNamed<void>(name);

  /// Whether Mirage opens for [access]: only in a build compiled with views
  /// ([gate], `BULL_MULTI_VIEW`), to a superuser with developer mode on. The
  /// route and every entry to it read this one predicate.
  static bool isOpenTo(
    ViewsRouteAccess access, {
    bool gate = multiViewSupported,
  }) => gate && access.isSuperuser && access.isDevModeEnabled;

  /// The name of Mirage in [localeName], for an entry that opens it.
  static String title(String localeName) =>
      viewsCopy(localeName).viewsMirageTitle;
}

/// What the route gate reads at each navigation: Mirage is a developer tool,
/// open only to a superuser with developer mode on.
typedef ViewsRouteAccess = ({bool isSuperuser, bool isDevModeEnabled});

/// Mounts the views screens. With [enabled] false, the production state, it
/// contributes no route and every widget it builds is empty: the gate decides
/// nothing about access, it only keeps the screens out of a build that cannot
/// open more than one view.
final class ViewsFeature {
  final bool enabled;
  final ViewsPort? _port;

  /// Routes to register in the root router. Empty while the gate is closed.
  final List<RouteBase> routes;

  ViewsFeature._(this.enabled, this._port, this.routes);

  /// [readRouteAccess] is read at every navigation to Mirage; unless the
  /// user is a superuser with developer mode on, the route redirects to
  /// [gateClosedRedirectPath]. [onBackUp] opens the existing backup test
  /// flow, needed before a PIN protects a seed. [walletTrailing] builds the
  /// trailing part of a wallet row, its balance, when the host has one.
  factory ViewsFeature.mount({
    required SecretsInventory inventory,
    required bool enabled,
    required ViewsRouteAccess Function(BuildContext context) readRouteAccess,
    required String gateClosedRedirectPath,
    required Future<void> Function(BuildContext context) onBackUp,
    Widget Function(BuildContext context, String walletId)? walletTrailing,
  }) => ViewsFeature._forPort(
    enabled ? SecretsViewsPort(inventory) : null,
    enabled: enabled,
    readRouteAccess: readRouteAccess,
    gateClosedRedirectPath: gateClosedRedirectPath,
    host: ViewsHost(onBackUp: onBackUp, walletTrailing: walletTrailing),
  );

  /// For tests: the same feature over any [ViewsPort].
  @visibleForTesting
  factory ViewsFeature.forPort(
    ViewsPort port, {
    required bool enabled,
    required ViewsRouteAccess Function(BuildContext context) readRouteAccess,
    String gateClosedRedirectPath = '/',
    ViewsHost host = const ViewsHost(onBackUp: _noBackUp),
  }) => ViewsFeature._forPort(
    port,
    enabled: enabled,
    readRouteAccess: readRouteAccess,
    gateClosedRedirectPath: gateClosedRedirectPath,
    host: host,
  );

  factory ViewsFeature._forPort(
    ViewsPort? port, {
    required bool enabled,
    required ViewsRouteAccess Function(BuildContext context) readRouteAccess,
    required String gateClosedRedirectPath,
    required ViewsHost host,
  }) {
    final routes = enabled && port != null
        ? <RouteBase>[
            GoRoute(
              name: ViewsRouteData.name,
              path: ViewsRouteData.path,
              redirect: (context, state) => viewsRedirect(
                readRouteAccess(context),
                gate: enabled,
                gateClosedRedirectPath: gateClosedRedirectPath,
              ),
              builder: (context, state) => BlocProvider(
                create: (_) => viewsCubit(port),
                child: mirageScreen(
                  port,
                  host: host,
                  onBack: () => context.pop(),
                ),
              ),
            ),
          ]
        : const <RouteBase>[];
    return ViewsFeature._(enabled, port, routes);
  }

  /// The switcher of the view in use, its label and icon drawn in [color],
  /// the theme token of the surface it sits on; empty while the gate is
  /// closed.
  Widget switcher({Color? color}) {
    final port = _port;
    if (!enabled || port == null) return const SizedBox.shrink();
    return BlocProvider(
      create: (_) => viewsCubit(port, loadWallets: false),
      child: ViewSwitcher(color: color),
    );
  }
}

Future<void> _noBackUp(BuildContext context) async {}

/// The route gate of Mirage: null lets the navigation through, otherwise the
/// path to go to instead.
@visibleForTesting
String? viewsRedirect(
  ViewsRouteAccess access, {
  required bool gate,
  required String gateClosedRedirectPath,
}) =>
    ViewsRouteData.isOpenTo(access, gate: gate) ? null : gateClosedRedirectPath;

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
