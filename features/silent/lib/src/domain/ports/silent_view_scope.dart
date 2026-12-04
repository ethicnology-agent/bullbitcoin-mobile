import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/silent_failure.dart';

/// What the active wallet view may see of the single Silent Payments instance.
///
/// `Ok(false)` means "not in this view" and hides the instance as if it did not
/// exist. A read failure is an `Err`, never a `false`: the caller reports a
/// generic failure rather than projecting "not set up" from storage it could
/// not read.
abstract interface class SilentViewScope {
  /// Whether the active view holds the seed with [fingerprint].
  @useResult
  Future<Result<bool, SilentFailure>> holdsSeed(Fingerprint fingerprint);

  /// Whether the active view is the installation's legacy view, the one every
  /// wallet that existed before views was imported into. Only that view can
  /// prove the owner of an instance created before owners were recorded.
  @useResult
  Future<Result<bool, SilentFailure>> isLegacyView();

  /// Whether the installation has exactly one view, the active one. While it
  /// does, the shipped code opened the instance from that view's default seed
  /// on every load, so an instance without a recorded owner is provably its.
  @useResult
  Future<Result<bool, SilentFailure>> isSoleView();
}
