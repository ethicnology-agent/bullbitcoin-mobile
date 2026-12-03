import 'package:bull_logger/bull_logger.dart';
import 'package:primitives/primitives.dart';

import 'domain/local_notification.dart';
import 'domain/notification_owner.dart';
import 'domain/ports/local_notification_port.dart';
import 'domain/ports/notification_policy_port.dart';
import 'domain/notifications_failure.dart';
import 'domain/observation.dart';
import 'domain/repositories/notification_store_repository.dart';

/// Wallet and Ark notifications, each created and shown only while
/// [NotificationPolicyPort] lets its owner surface.
final class NotificationsFacade {
  final LocalNotificationPort _gateway;
  final NotificationStoreRepository _outbox;
  final NotificationPolicyPort _policy;
  bool? _allowed;

  NotificationsFacade({
    required this._gateway,
    required this._outbox,
    required this._policy,
  });

  Future<Result<void, NotificationsFailure>> initialize() =>
      _gateway.initialize();

  /// Reserves an ID for a durable non-outbox notification.
  Future<Result<int, NotificationsFailure>> reservePlatformId() =>
      _outbox.reservePlatformId();

  /// The complete history of a sync completed in the foreground, never a
  /// snapshot reload. What it holds is never announced.
  Future<Result<void, NotificationsFailure>> recordForeground(
    Observation observation,
  ) => _outbox.recordForeground(observation);

  /// The complete history of a background sync: events stored for the first
  /// time become one pending aggregate of [owner], built by [aggregate], when
  /// the policy lets [owner] surface now. Otherwise they are recorded
  /// silently, and never surface later.
  Future<Result<BackgroundObservation, NotificationsFailure>> recordBackground(
    Observation observation,
    LocalNotification Function(List<String> newEventIds) aggregate, {
    required NotificationOwner owner,
  }) async {
    final permitted = await _permits(owner);
    final result = await _outbox.recordBackground(
      observation,
      permitted ? aggregate : null,
      owner: owner,
    );
    if (result case Ok(:final value)) {
      log.fine('Notifications observed outcome=${value.name}');
    }
    return result;
  }

  /// Withdraws every wallet and Ark notification: pending aggregates are
  /// deleted unshown, and every notification of the app already shown or
  /// scheduled is removed. Call it once a lock, a Mirage activation or a view
  /// switch is visible to the policy. A delivery racing it re-reads the
  /// policy after showing and removes what it showed.
  Future<Result<void, NotificationsFailure>> withdrawAll() async {
    final discarded = await _outbox.discardPending();
    final cancelled = await _gateway.cancelAll();
    if (discarded case Err(:final failure)) return Err(failure);
    if (cancelled case Err(:final failure)) return Err(failure);
    log.fine('Notifications withdrawn');
    return const Ok(null);
  }

  Future<Result<void, NotificationsFailure>> deliverPending() async {
    final enabled = await _gateway.isEnabled();
    if (enabled case Ok(:final value) when value != _allowed) {
      _allowed = value;
      log.config('Notification permission changed allowed=$value');
    }
    switch (enabled) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: false):
        // A show would be a silent no-op. Settle without showing: granting
        // the permission later announces only payments seen from then on,
        // never a backlog of old ones.
        final dropped = await _settlePending(show: false);
        if (dropped case Err(:final failure)) return Err(failure);
        return const Err(NotificationsPermissionDeniedFailure());
      case Ok():
        return _settlePending(show: true);
    }
  }

  /// One aggregate at a time: a failure leaves the others pending, unclaimed.
  /// An aggregate the policy refuses is settled unshown, so it never surfaces
  /// later; one shown while the policy changed is removed again.
  Future<Result<void, NotificationsFailure>> _settlePending({
    required bool show,
  }) async {
    var count = 0;
    var withheld = 0;
    var unreadable = false;
    while (true) {
      final ClaimedNotification claim;
      switch (await _outbox.claimNext()) {
        case Err(:final failure):
          return Err(failure);
        case Ok(value: null):
          if (count > 0) {
            log.fine(
              'Notifications settled shown=${show ? count - withheld : 0} denied=${show ? 0 : count} withheld=$withheld',
            );
          }
          return unreadable
              ? const Err(NotificationsPolicyUnavailableFailure())
              : const Ok(null);
        case Ok(:final value?):
          claim = value;
      }
      if (show) {
        final owner = claim.owner;
        final decision = owner == null
            ? const Err<bool, NotificationsFailure>(
                NotificationsPolicyUnavailableFailure(),
              )
            : await _policy.mayNotify(owner);
        if (decision is Err) {
          unreadable = true;
          log.warning('Notification policy unavailable');
        }
        if (decision case Ok(value: true)) {
          final shown = await _gateway.show(
            claim.notification,
            platformId: claim.platformId,
          );
          if (shown case Err(:final failure)) {
            final released = await _outbox.release(claim);
            if (released case Err(:final failure)) return Err(failure);
            return Err(failure);
          }
          // The policy may have changed while showing, after the withdrawal
          // that followed the change: read it again and remove what it no
          // longer lets surface.
          if (owner == null || !await _permits(owner)) {
            final removed = await _gateway.cancel(claim.platformId);
            if (removed case Err(failure: final cancelFailure)) {
              final settled = await _outbox.settle(claim);
              if (settled case Err(:final failure)) return Err(failure);
              return Err(cancelFailure);
            }
            withheld++;
          }
        } else {
          withheld++;
        }
      }
      final settled = await _outbox.settle(claim);
      if (settled case Err(:final failure)) return Err(failure);
      count++;
    }
  }

  /// Only an explicit yes lets [owner] surface; an unreadable policy refuses.
  Future<bool> _permits(NotificationOwner owner) async {
    final decision = await _policy.mayNotify(owner);
    if (decision is Err) log.warning('Notification policy unavailable');
    return switch (decision) {
      Ok(:final value) => value,
      Err() => false,
    };
  }
}
