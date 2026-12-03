import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/ports/silent_view_scope.dart';
import 'package:silent/src/domain/silent_failure.dart';

/// Temporary scope that holds every seed in the legacy view, which keeps the
/// behaviour of an installation without views.
///
/// TODO(mirage): wire to the secrets ActiveViewScope in slice 2/3 integration,
/// then delete this class.
final class SilentUnscopedView implements SilentViewScope {
  const SilentUnscopedView();

  @override
  Future<Result<bool, SilentFailure>> holdsSeed(
    Fingerprint fingerprint,
  ) async => const Ok(true);

  @override
  Future<Result<bool, SilentFailure>> isLegacyView() async => const Ok(true);

  @override
  Future<Result<bool, SilentFailure>> isSoleView() async => const Ok(true);
}
