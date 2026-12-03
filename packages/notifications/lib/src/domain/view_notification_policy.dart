import 'package:primitives/primitives.dart';

import 'notification_owner.dart';
import 'notifications_failure.dart';
import 'ports/notification_policy_port.dart';

/// Resolves notification permission using a captured view's membership or the
/// installation's Mirage state when locked.
final class ViewNotificationPolicy<View extends Object>
    implements NotificationPolicyPort {
  final View? Function() _capture;
  final Future<Result<bool, Failure>> Function(View, String) _holdsWallet;
  final Future<Result<bool, Failure>> Function(View, Fingerprint) _holdsSeed;
  final Future<Result<bool, Failure>> Function() _readMirageActive;

  const ViewNotificationPolicy({
    required this._capture,
    required this._holdsWallet,
    required this._holdsSeed,
    required this._readMirageActive,
  });

  @override
  Future<Result<bool, NotificationsFailure>> mayNotify(
    NotificationOwner owner,
  ) async {
    final view = _capture();
    if (view != null) {
      final membership = switch (owner) {
        WalletNotificationOwner(:final walletId) => _holdsWallet(
          view,
          walletId,
        ),
        SeedNotificationOwner(:final parent) => _holdsSeed(view, parent),
      };
      return (await membership).mapErr((_) => _unavailable);
    }
    final active = await _readMirageActive();
    if (_capture() != null) return const Ok(false);
    return active.map((mirage) => !mirage).mapErr((_) => _unavailable);
  }
}

const _unavailable = NotificationsPolicyUnavailableFailure();
