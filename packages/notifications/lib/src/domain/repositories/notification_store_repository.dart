import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

import '../local_notification.dart';
import '../notification_owner.dart';
import '../notifications_failure.dart';
import '../observation.dart';

/// What a background observation did with its topic.
enum BackgroundObservation {
  /// The foreground never observed the topic: nothing is recorded.
  topicNotInitialized,

  /// Every event was already stored.
  nothingNew,

  /// The new events became one pending aggregate.
  enqueued,

  /// The new events were stored without an aggregate: they never surface.
  recordedSilently,
}

final class ClaimedNotification {
  final LocalNotification notification;
  final String claimToken;
  final int platformId;

  /// Who the aggregate is about; null when its stored owner is unreadable.
  final NotificationOwner? owner;

  const ClaimedNotification({
    required this.notification,
    required this.claimToken,
    required this.platformId,
    required this.owner,
  });
}

/// Observed events per topic and the aggregates waiting to be shown.
abstract interface class NotificationStoreRepository {
  /// Reserves a platform ID permanently, without creating an outbox entry.
  @useResult
  Future<Result<int, NotificationsFailure>> reservePlatformId();

  /// Records the complete history a foreground sync saw. The first one
  /// initializes the topic silently, even when the history is empty.
  @useResult
  Future<Result<void, NotificationsFailure>> recordForeground(
    Observation observation,
  );

  /// Records the complete history a background sync saw. An uninitialized
  /// topic is ignored. Events stored for the first time become one pending
  /// aggregate of [owner], built by [aggregate], in the same transaction.
  /// Without [aggregate], they are stored silently and never surface.
  @useResult
  Future<Result<BackgroundObservation, NotificationsFailure>> recordBackground(
    Observation observation,
    LocalNotification Function(List<String> newEventIds)? aggregate, {
    required NotificationOwner owner,
  });

  /// Claims the oldest pending aggregate, or one whose claim expired.
  @useResult
  Future<Result<ClaimedNotification?, NotificationsFailure>> claimNext({
    DateTime? now,
  });

  /// Deletes a claimed aggregate once shown, or deliberately not shown.
  @useResult
  Future<Result<void, NotificationsFailure>> settle(ClaimedNotification claim);

  /// Gives a claimed aggregate back for a later delivery.
  @useResult
  Future<Result<void, NotificationsFailure>> release(ClaimedNotification claim);

  /// Runs [body] as the store's exclusive section: no other connection, in
  /// any isolate, enters one or writes the store until it ends. Writes of
  /// this repository made by [body] belong to the section. Waits up to [wait]
  /// for another isolate's section, without blocking this isolate.
  @useResult
  Future<Result<T, NotificationsFailure>> exclusive<T>(
    Future<T> Function() body, {
    Duration wait,
  });

  /// Keeps a claimed aggregate whose show must still be removed from the
  /// platform: it is never shown again, only cancelled.
  @useResult
  Future<Result<void, NotificationsFailure>> markCancelOwed(
    ClaimedNotification claim,
  );

  /// The shows still to be removed from the platform.
  @useResult
  Future<Result<List<({String eventId, int platformId})>, NotificationsFailure>>
  owedCancels();

  /// Forgets an owed removal once done: [eventId]'s, or every one after the
  /// platform removed everything.
  @useResult
  Future<Result<void, NotificationsFailure>> clearCancelOwed([String? eventId]);

  /// Deletes every aggregate, pending or being delivered, so none surfaces
  /// later. Their events stay observed. Returns how many were deleted.
  @useResult
  Future<Result<int, NotificationsFailure>> discardPending();

  Future<void> close();
}
