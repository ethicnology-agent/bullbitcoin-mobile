import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId;

import '../views_failure.dart';
import '../views_port.dart';

/// Deletes an opened view other than the one in use. The inventory refuses
/// the last view and a view that alone holds a seed.
final class DeleteViewUsecase {
  final ViewsPort _port;

  const DeleteViewUsecase(this._port);

  Future<Result<void, ViewsFailure>> execute(ViewId id) => _port.delete(id);
}
