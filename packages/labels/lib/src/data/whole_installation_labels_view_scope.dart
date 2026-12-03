import 'package:labels/src/domain/label_failure.dart';
import 'package:labels/src/domain/labels_view_scope.dart';
import 'package:primitives/primitives.dart';

// TODO(mirage): wire to the secrets ActiveViewScope in slice 2/3 integration.
/// Holds every wallet, so the export behaves as before views existed.
final class WholeInstallationLabelsViewScope implements LabelsViewScope {
  const WholeInstallationLabelsViewScope();

  @override
  Future<Result<bool, LabelFailure>> holdsWallet(String walletId) async =>
      const Ok(true);
}
