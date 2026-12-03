import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:secrets/storage.dart' show SecretsInventory;

import 'data/secrets_views_port.dart';
import 'domain/views_port.dart';
import 'presentation/views_cubit.dart';
import 'ui/view_switcher.dart';
import 'ui/views_screen.dart';

/// The typed route of the list of views.
final class ViewsRouteData {
  const ViewsRouteData();

  static const name = 'views';
  static const path = '/views';

  Future<void> push(BuildContext context) => context.pushNamed<void>(name);
}

/// Mounts the views screens. Every build supports several views; the list of
/// views is reachable only while [developerMode] answers true, read at each
/// navigation, and otherwise redirects to [fallback]. Nothing here decides
/// access: the inventory in `secrets` decides which views a session opened.
final class ViewsFeature {
  final ViewsPort _port;

  /// Routes to register in the root router.
  final List<RouteBase> routes;

  ViewsFeature._(this._port, this.routes);

  factory ViewsFeature.mount({
    required SecretsInventory inventory,
    required Future<bool> Function() developerMode,
    required String fallback,
  }) => ViewsFeature._forPort(
    SecretsViewsPort(inventory),
    developerMode: developerMode,
    fallback: fallback,
  );

  /// For tests: the same feature over any [ViewsPort].
  @visibleForTesting
  factory ViewsFeature.forPort(
    ViewsPort port, {
    required Future<bool> Function() developerMode,
    String fallback = '/',
  }) => ViewsFeature._forPort(
    port,
    developerMode: developerMode,
    fallback: fallback,
  );

  factory ViewsFeature._forPort(
    ViewsPort port, {
    required Future<bool> Function() developerMode,
    required String fallback,
  }) => ViewsFeature._(port, <RouteBase>[
    GoRoute(
      name: ViewsRouteData.name,
      path: ViewsRouteData.path,
      // Read at every navigation, so turning developer mode off closes the
      // screen without a restart.
      redirect: (context, state) async =>
          await developerMode() ? null : fallback,
      builder: (context, state) => BlocProvider(
        create: (_) => ViewsCubit(port),
        child: ViewsScreen(onBack: () => context.pop()),
      ),
    ),
  ]);

  /// The switcher of the view in use.
  Widget switcher() => BlocProvider(
    create: (_) => ViewsCubit(_port),
    child: const ViewSwitcher(),
  );
}
