import 'package:secrets/storage.dart' show ViewId, ViewSummary;

import '../views_port.dart';

/// The views the session opened and the one in use, as the port knows them
/// now. Empty and null while locked.
final class GetViewsUsecase {
  final ViewsPort _port;

  const GetViewsUsecase(this._port);

  ({List<ViewSummary> views, ViewId? active}) execute() =>
      (views: _port.views, active: _port.active);
}
