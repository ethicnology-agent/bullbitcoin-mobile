import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewSummary;

import '../entities/view_pin_plan.dart';
import '../entities/view_selection.dart';
import '../views_failure.dart';
import '../views_port.dart';

/// Makes a view from the view in use, holding a [ViewSelection] and
/// protected as its [ViewPinPlan] says, in one step. Nothing is written
/// before it runs.
final class CreateViewUsecase {
  final ViewsPort _port;

  const CreateViewUsecase(this._port);

  /// [pins] are the new PINs in the order of [ViewPinPlan.pinTargets]; they
  /// go straight to the port and are not kept.
  Future<Result<ViewSummary, ViewsFailure>> execute({
    required String name,
    required ViewSelection selection,
    required ViewPinPlan plan,
    List<String> pins = const [],
  }) async {
    final clean = name.trim();
    if (clean.isEmpty) return const Err(ViewsInvalidNameFailure());
    final protection = plan.protection(pins);
    if (selection.isEmpty || protection == null) {
      return const Err(ViewsUnexpectedFailure());
    }
    return _port.create(
      name: clean,
      selection: selection,
      protection: protection,
    );
  }
}
