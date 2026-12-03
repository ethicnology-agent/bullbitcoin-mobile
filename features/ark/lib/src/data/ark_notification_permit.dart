import 'package:notifications/notifications.dart';
import 'package:primitives/primitives.dart';

/// Whether an Ark notification about the seed [parent] may surface now: only
/// an explicit yes of the view policy; an unreadable policy refuses.
Future<bool> arkNotificationPermitted(
  NotificationPolicyPort policy,
  Fingerprint parent,
) async => switch (await policy.mayNotify(SeedNotificationOwner(parent))) {
  Ok(:final value) => value,
  Err() => false,
};

/// A reminder for a seed needs both the inventory's own veto [inventory] and
/// the view policy, asked in that order at every decision.
Future<bool> Function(Fingerprint parent) arkReminderPermit(
  Future<bool> Function(Fingerprint parent) inventory,
  NotificationPolicyPort policy,
) =>
    (parent) async =>
        await inventory(parent) &&
        await arkNotificationPermitted(policy, parent);
