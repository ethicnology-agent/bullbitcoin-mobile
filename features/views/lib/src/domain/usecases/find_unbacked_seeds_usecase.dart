import 'package:primitives/primitives.dart';

import '../entities/view_pin_plan.dart';
import '../entities/view_selection.dart';
import '../views_failure.dart';
import '../views_port.dart';

/// The seeds without a tested backup that a new view would put behind a PIN:
/// none without any PIN, every view's with the first PIN, else those of the
/// selection. Read only: the creation decides again when it writes.
final class FindUnbackedSeedsUsecase {
  final ViewsPort _port;

  const FindUnbackedSeedsUsecase(this._port);

  Future<Result<List<Fingerprint>, ViewsFailure>> execute(
    ViewSelection selection, {
    required ViewPinPlan plan,
  }) async {
    if (!plan.protects) return const Ok([]);
    final everyView = plan.protectsEveryView;
    if (!everyView && selection.secrets.isEmpty) return const Ok([]);
    return _port.unbacked(secrets: selection.secrets, everyView: everyView);
  }
}
