import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId;

import '../views_failure.dart';
import '../views_port.dart';

/// Puts an opened view in use.
final class ActivateViewUsecase {
  final ViewsPort _port;

  const ActivateViewUsecase(this._port);

  Future<Result<void, ViewsFailure>> execute(ViewId id) => _port.activate(id);
}
