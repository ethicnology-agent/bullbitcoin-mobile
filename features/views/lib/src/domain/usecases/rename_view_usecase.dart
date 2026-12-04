import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId;

import '../views_failure.dart';
import '../views_port.dart';

/// Renames an opened view.
final class RenameViewUsecase {
  final ViewsPort _port;

  const RenameViewUsecase(this._port);

  Future<Result<void, ViewsFailure>> execute(ViewId id, String name) =>
      _port.rename(id, name);
}
