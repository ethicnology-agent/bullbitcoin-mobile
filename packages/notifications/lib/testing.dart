/// Test doubles for the notification capability.
library;

import 'package:primitives/primitives.dart';

import 'src/domain/notification_owner.dart';
import 'src/domain/notifications_failure.dart';
import 'src/domain/ports/notification_policy_port.dart';

/// Answers from [decide] at each question, as the durable policy is read at
/// each question; by default every owner may surface.
final class FakeNotificationPolicy implements NotificationPolicyPort {
  Result<bool, NotificationsFailure> Function(NotificationOwner owner) decide;
  final List<NotificationOwner> asked = [];

  FakeNotificationPolicy([
    Result<bool, NotificationsFailure> Function(NotificationOwner owner)?
    decide,
  ]) : decide = decide ?? ((_) => const Ok(true));

  @override
  Future<Result<bool, NotificationsFailure>> mayNotify(
    NotificationOwner owner,
  ) async {
    asked.add(owner);
    return decide(owner);
  }
}
