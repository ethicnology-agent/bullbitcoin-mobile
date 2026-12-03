import 'package:primitives/primitives.dart';

import '../entities/view_selection.dart';
import '../views_failure.dart';
import '../views_port.dart';

/// The seeds without a tested backup that a new view would put behind a PIN.
/// Read only: the creation decides again when it writes.
final class FindUnbackedSeedsUsecase {
  final ViewsPort _port;

  const FindUnbackedSeedsUsecase(this._port);

  /// [protected] is false when the new view opens without any PIN, which
  /// needs no backup; [everyView] when the first PIN protects every view.
  Future<Result<List<Fingerprint>, ViewsFailure>> execute(
    ViewSelection selection, {
    required bool everyView,
    required bool protected,
  }) async {
    if (!protected) return const Ok([]);
    if (!everyView && selection.secrets.isEmpty) return const Ok([]);
    return _port.unbacked(secrets: selection.secrets, everyView: everyView);
  }
}
