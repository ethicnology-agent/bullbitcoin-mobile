import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewSummary;

import '../views_failure.dart';
import '../views_port.dart';

/// Makes a view from the view in use.
final class CreateViewUsecase {
  final ViewsPort _port;

  const CreateViewUsecase(this._port);

  Future<Result<ViewSummary, ViewsFailure>> execute(String name) =>
      _port.create(name);
}
