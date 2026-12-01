import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewSummary;

import '../entities/view_pin_plan.dart';
import '../entities/view_selection.dart';
import '../views_failure.dart';
import '../views_port.dart';

/// Makes a view from the view in use, holding [selection] and protected as
/// [plan] says, in one step. Nothing is written before it runs.
final class CreateViewUsecase {
  final ViewsPort _port;

  const CreateViewUsecase(this._port);

  /// [pins] are the new PINs in the order of [plan]; [currentPin] proves the
  /// PIN of the view in use when [plan] asks for it. Neither is kept.
  Future<Result<ViewSummary, ViewsFailure>> execute({
    required String name,
    required ViewSelection selection,
    required ViewPinPlan plan,
    List<String> pins = const [],
    String? currentPin,
  }) {
    if (pins.length != plan.newPins) {
      return Future.value(const Err(ViewsUnexpectedFailure()));
    }
    if (plan.asksCurrentPin && currentPin == null) {
      return Future.value(const Err(ViewsPinRefusedFailure()));
    }
    return _port.create(
      name,
      selection: selection,
      plan: plan,
      pins: pins,
      currentPin: plan.asksCurrentPin ? currentPin : null,
    );
  }
}
