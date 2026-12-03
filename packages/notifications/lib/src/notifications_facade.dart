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
  /// switch is visible to the policy.
  ///
  /// It runs as the store's exclusive section, like every decision to show:
  /// a show decided before it, in any isolate, ends before it removes
  /// everything, and every show decided after it reads the new policy. Once
  /// it returns Ok, nothing authorized under the old state is displayed.
  ///
  /// It waits up to [wait] for another isolate's section, without blocking
  /// this isolate. If it still fails, it returns the failure and stays owed:
  /// the next call to this facade (another withdrawal, a delivery, a show)
  /// withdraws first, and the integrator retries on the next transition.
  Future<Result<void, NotificationsFailure>> withdrawAll({
    Duration wait = withdrawalWait,
  }) async {
    _withdrawalOwed = true;
    final withdrawn = await _outbox.exclusive(_settleOwed, wait: wait);
    final result = switch (withdrawn) {
      Err(:final failure) => Err<void, NotificationsFailure>(failure),
      Ok(:final value) => value,
    };
    if (result is Err) log.warning('Notification withdrawal still owed');
    return result;
  }

  /// How long a withdrawal waits for another isolate's section.
  static const withdrawalWait = Duration(seconds: 30);

  /// Whether a withdrawal failed and is still to be done.
  bool get withdrawalOwed => _withdrawalOwed;
  bool _withdrawalOwed = false;

  /// Within the section: does an owed withdrawal, if any.
  Future<Result<void, NotificationsFailure>> _settleOwed() async {
    if (!_withdrawalOwed) return const Ok(null);
    final discarded = await _outbox.discardPending();
    if (discarded case Err(:final failure)) return Err(failure);
    final cancelled = await _gateway.cancelAll();
    if (cancelled case Err(:final failure)) return Err(failure);
    // Everything is off the platform: no removal is owed any more.
    final cleared = await _outbox.clearCancelOwed();
    if (cleared case Err(:final failure)) return Err(failure);
    _withdrawalOwed = false;
    log.fine('Notifications withdrawn');
    return const Ok(null);
  }

  /// Runs [show] only when the policy lets [owner] surface now, decided and
  /// shown within the store's exclusive section, so that no withdrawal runs
  /// in between, in any isolate. Ok(false) when refused, an unreadable policy
  /// included; Err when the section or [show] failed.
  ///
  /// The policy is read again once shown: a transition that landed while
  /// showing, even after a withdrawal gave up waiting for this section, gets
  /// what was just shown removed through [remove].
  Future<Result<bool, NotificationsFailure>> surface(
    NotificationOwner owner,
    Future<Result<void, NotificationsFailure>> Function() show, {
    required Future<Result<void, NotificationsFailure>> Function() remove,
  }) async {
    final surfaced = await _outbox.exclusive(() async {
      if (await _settleOwed() case Err(:final failure)) {
        return Err<bool, NotificationsFailure>(failure);
      }
      if (!await _permits(owner)) {
        return const Ok<bool, NotificationsFailure>(false);
      }
      final shown = await show();
      if (shown case Err(:final failure)) {
        return Err<bool, NotificationsFailure>(failure);
      }
      if (!await _permits(owner)) {
        final removed = await remove();
        if (removed case Err(:final failure)) {
          return Err<bool, NotificationsFailure>(failure);
        }
        return const Ok<bool, NotificationsFailure>(false);
      }
      return const Ok<bool, NotificationsFailure>(true);
    });
    return switch (surfaced) {
      Err(:final failure) => Err(failure),
      Ok(:final value) => value,
    };
  }

  /// Runs [body] within the store's exclusive section, for a caller that
  /// decides and schedules several notifications at once.
  Future<Result<T, NotificationsFailure>> exclusively<T>(
    Future<T> Function() body,
  ) async {
    final settled = await _outbox.exclusive(_settleOwed);
    if (settled case Err(:final failure) || Ok(value: Err(:final failure))) {
      return Err(failure);
    }
    return _outbox.exclusive(body);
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
  /// Each is claimed, decided, shown and settled within the store's exclusive
  /// section. An aggregate the policy refuses is settled unshown, so it never
  /// surfaces later.
  Future<Result<void, NotificationsFailure>> _settlePending({
    required bool show,
  }) async {
    var count = 0;
    var withheld = 0;
    var unreadable = false;
    while (true) {
      final step = await _outbox.exclusive(() async {
        if (await _settleOwed() case Err(:final failure)) {
          return Err<bool, NotificationsFailure>(failure);
        }
        if (await _retryOwedCancels() case Err(:final failure)) {
          return Err<bool, NotificationsFailure>(failure);
        }
        final ClaimedNotification claim;
        switch (await _outbox.claimNext()) {
          case Err(:final failure):
            return Err<bool, NotificationsFailure>(failure);
          case Ok(value: null):
            return const Ok<bool, NotificationsFailure>(false);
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
              if (released case Err(:final failure)) {
                return Err<bool, NotificationsFailure>(failure);
              }
              return Err<bool, NotificationsFailure>(failure);
            }
            // Read again once shown: a transition that landed meanwhile,
            // even after a withdrawal gave up waiting for this section,
            // removes what was just shown. This worker owns its late shows.
            if (owner == null || !await _permits(owner)) {
              final removed = await _gateway.cancel(claim.platformId);
              if (removed case Err(failure: final cancelFailure)) {
                // Kept, never shown again: the next delivery or withdrawal
                // retries the removal.
                final owed = await _outbox.markCancelOwed(claim);
                if (owed case Err(:final failure)) {
                  return Err<bool, NotificationsFailure>(failure);
                }
                return Err<bool, NotificationsFailure>(cancelFailure);
              }
              withheld++;
            }
          } else {
            withheld++;
          }
        }
        final settled = await _outbox.settle(claim);
        if (settled case Err(:final failure)) {
          return Err<bool, NotificationsFailure>(failure);
        }
        count++;
        return const Ok<bool, NotificationsFailure>(true);
      });
      switch (step) {
        case Err(:final failure):
        case Ok(value: Err(:final failure)):
          return Err(failure);
        case Ok(value: Ok(value: true)):
          continue;
        case Ok():
          if (count > 0) {
            log.fine(
              'Notifications settled shown=${show ? count - withheld : 0} denied=${show ? 0 : count} withheld=$withheld',
            );
          }
          return unreadable
              ? const Err(NotificationsPolicyUnavailableFailure())
              : const Ok(null);
      }
    }
  }

  /// Within the section: removes the shows whose removal failed before.
  Future<Result<void, NotificationsFailure>> _retryOwedCancels() async {
    final List<({String eventId, int platformId})> owed;
    switch (await _outbox.owedCancels()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        owed = value;
    }
    for (final (:eventId, :platformId) in owed) {
      final removed = await _gateway.cancel(platformId);
      if (removed case Err(:final failure)) return Err(failure);
      final cleared = await _outbox.clearCancelOwed(eventId);
      if (cleared case Err(:final failure)) return Err(failure);
    }
    return const Ok(null);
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
