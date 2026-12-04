import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

import '../notification_owner.dart';
import '../notifications_failure.dart';

/// Whether a wallet or Ark notification may surface now.
///
/// While the app is locked on an installation where Mirage is active, nothing
/// may surface; once unlocked, only what the active view owns. The answer is
/// read at the moment of asking, from durable state, so a decision taken before
/// a lock, an activation or a view switch is never reused after it.
///
/// A refused event is recorded silently and never surfaces later. Background
/// work (sync, claims, renewals) never depends on this answer.
abstract interface class NotificationPolicyPort {
  /// Ok(true) when [owner]'s notification may be created or shown now,
  /// Ok(false) when it may not, Err when the policy cannot be read: callers
  /// refuse then, exactly as for Ok(false).
  @useResult
  Future<Result<bool, NotificationsFailure>> mayNotify(NotificationOwner owner);
}
