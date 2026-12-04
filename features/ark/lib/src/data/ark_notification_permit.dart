import 'package:notifications/notifications.dart';
import 'package:notifications/setup.dart';

import '../domain/ark_failure.dart';
import 'sqlite_ark_reminder_repository.dart' show ArkReminderExclusion;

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

/// Reminders decided and scheduled as the outbox's exclusive section, shared
/// with every withdrawal. Without an outbox nothing is scheduled.
ArkReminderExclusion arkReminderExclusion(
  Future<NotificationsFacade?> Function() outbox,
) => (body) async {
  final NotificationsFacade? facade;
  try {
    facade = await outbox();
  } on Exception {
    return const Err(ArkReminderUnavailableFailure());
  }
  if (facade == null) return const Err(ArkReminderUnavailableFailure());
  return switch (await facade.exclusively(body)) {
    Ok(:final value) => value,
    Err() => const Err(ArkReminderUnavailableFailure()),
  };
};
