import 'package:primitives/primitives.dart';

import '../views_failure.dart';
import '../views_port.dart';

/// Whether the view in use lets background sync read its descriptors.
final class SetViewBackgroundUsecase {
  final ViewsPort _port;

  const SetViewBackgroundUsecase(this._port);

  Future<Result<void, ViewsFailure>> execute(bool enabled) =>
      _port.setBackground(enabled);
}
