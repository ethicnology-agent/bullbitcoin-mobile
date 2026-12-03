import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewSummary;

import '../entities/new_view_protection.dart';
import '../entities/view_selection.dart';
import '../views_failure.dart';
import '../views_port.dart';

/// Makes a view from the view in use, holding [ViewSelection] and protected
/// as asked, in one step. Nothing is written before it runs.
final class CreateViewUsecase {
  final ViewsPort _port;

  const CreateViewUsecase(this._port);

  /// The PINs in [protection] go straight to the port and are not kept.
  Future<Result<ViewSummary, ViewsFailure>> execute({
    required String name,
    required ViewSelection selection,
    required NewViewProtection protection,
  }) {
    final clean = name.trim();
    if (clean.isEmpty) {
      return Future.value(const Err(ViewsInvalidNameFailure()));
    }
    if (selection.isEmpty) {
      return Future.value(const Err(ViewsUnexpectedFailure()));
    }
    return _port.create(
      name: clean,
      selection: selection,
      protection: protection,
    );
  }
}
