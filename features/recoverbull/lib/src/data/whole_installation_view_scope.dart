import 'package:primitives/primitives.dart';

import '../domain/recoverbull_failure.dart';
import '../domain/recoverbull_view_scope.dart';

// TODO(mirage): wire to the secrets ActiveViewScope in slice 2/3 integration.
/// One view holding every seed and the whole installation, as before views
/// existed.
final class WholeInstallationViewScope
    implements RecoverBullViewScope, RecoverBullView {
  const WholeInstallationViewScope();

  @override
  Future<Result<RecoverBullView, RecoverBullFailure>> current() async =>
      Ok(this);

  @override
  Stream<void> get changes => const Stream.empty();

  @override
  bool get isCurrent => true;

  @override
  Future<Result<bool, RecoverBullFailure>> holdsSeed(
    Fingerprint fingerprint,
  ) async => const Ok(true);

  @override
  Future<Result<bool, RecoverBullFailure>> holdsWholeInstallation() async =>
      const Ok(true);
}
