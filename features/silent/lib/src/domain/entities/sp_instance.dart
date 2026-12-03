import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/entities/sp_backend_config.dart';

/// The single Silent Payments instance as the active view sees it.
///
/// An instance belongs to the seed it was opened from. A view that does not
/// hold that seed sees [SpInstanceHidden], which every read projects as "not
/// set up"; only setup tells it apart from [SpInstanceAbsent], and refuses.
sealed class SpInstance {
  const SpInstance();

  /// The configuration this view may use, or null when it sees no instance.
  SpBackendConfig? get visibleConfig => switch (this) {
    SpInstanceOwned(:final config, revoked: false) => config,
    SpInstanceOwned() => null,
    SpInstanceAbsent() || SpInstanceHidden() => null,
  };
}

/// No instance is stored: a setup may create one.
final class SpInstanceAbsent extends SpInstance {
  const SpInstanceAbsent();
}

/// An instance this view holds the owner seed of. A [revoked] one reads as
/// not set up and is never reopened; only its revoke may be completed.
final class SpInstanceOwned extends SpInstance {
  final SpBackendConfig config;
  final Fingerprint owner;
  final bool revoked;

  const SpInstanceOwned({
    required this.config,
    required this.owner,
    this.revoked = false,
  });
}

/// An instance owned by a seed this view does not hold, or whose owner cannot
/// be proven. It stays on disk untouched and reads as absent.
final class SpInstanceHidden extends SpInstance {
  const SpInstanceHidden();
}
