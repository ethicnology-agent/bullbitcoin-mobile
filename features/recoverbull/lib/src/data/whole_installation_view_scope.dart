import 'package:primitives/primitives.dart';

import '../domain/recoverbull_failure.dart';
import '../domain/recoverbull_view_scope.dart';

// TODO(mirage): wire to the secrets ActiveViewScope in slice 2/3 integration.
/// Holds every seed and the whole installation, as before views existed.
final class WholeInstallationViewScope implements RecoverBullViewScope {
  const WholeInstallationViewScope();

  @override
  Future<Result<bool, RecoverBullFailure>> holdsSeed(
    Fingerprint fingerprint,
  ) async => const Ok(true);

  @override
  Future<Result<bool, RecoverBullFailure>> holdsWholeInstallation() async =>
      const Ok(true);
}
