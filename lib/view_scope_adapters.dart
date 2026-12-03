/// Temporary view-scope adapters for the features scoped to wallet views.
///
/// TODO(mirage): wire to the secrets ActiveViewScope in slice 2/3 integration.
/// Until then the active view holds everything and every notification may
/// surface, so behaviour is unchanged. Every composition root takes its
/// adapter from this file and nowhere else.
library;

import 'package:bull_ark/ark_setup.dart' show ArkViewScope;
import 'package:bull_ark/bull_ark.dart' show ArkFailure;
import 'package:notifications/notifications.dart';
import 'package:notifications/setup.dart';
import 'package:primitives/primitives.dart';

/// Lets every wallet and Ark notification surface.
const NotificationPolicyPort viewNotificationPolicy = _AllowAllNotifications();

final class _AllowAllNotifications implements NotificationPolicyPort {
  const _AllowAllNotifications();

  @override
  Future<Result<bool, NotificationsFailure>> mayNotify(
    NotificationOwner owner,
  ) async => const Ok(true);
}

/// Holds every seed: every Ark account is visible in the active view.
const ArkViewScope arkViewScope = _HoldsEverySeed();

final class _HoldsEverySeed implements ArkViewScope {
  const _HoldsEverySeed();

  @override
  Future<Result<Object, ArkFailure>> session() async => const Ok(0);

  @override
  Future<Result<bool, ArkFailure>> holdsSeed(Fingerprint parent) async =>
      const Ok(true);
}
