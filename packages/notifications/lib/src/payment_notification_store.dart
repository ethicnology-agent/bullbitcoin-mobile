import 'package:bull_logger/bull_logger.dart';
import 'package:path/path.dart' as p;
import 'package:primitives/primitives.dart';

import '../notifications.dart';
import 'domain/ports/notification_policy_port.dart';

const paymentNotificationOutboxFilename = 'notification_outbox.sqlite';

/// Existing outbox only. Its native storage remains open until the task closes.
Future<NotificationsFacade?> openBackgroundPaymentNotifications(
  String documents, {
  required LocalNotificationPort Function() gateway,
  required void Function(Future<void> Function()) onClose,
  required NotificationPolicyPort policy,
}) async {
  final NotificationStoreRepository outbox;
  switch (openExistingNotificationStore(
    p.join(documents, paymentNotificationOutboxFilename),
  )) {
    case Ok(:final value):
      outbox = value;
    case Err():
      log.warning('Background notifications unavailable category=storage');
      return null;
  }
  onClose(outbox.close);
  final notifications = NotificationsFacade(
    outbox: outbox,
    gateway: gateway(),
    policy: policy,
  );
  if (await notifications.initialize() case Err()) {
    log.warning('Background notifications unavailable category=initialization');
    return null;
  }
  log.fine('Background notifications ready');
  return notifications;
}

final class PaymentNotificationStoreUnavailable implements Exception {
  const PaymentNotificationStoreUnavailable();
}

/// One app-owned outbox, with retry after transient startup failures.
final class PaymentNotificationStore {
  final Future<String> Function() _documents;
  final Future<LocalNotificationPort> Function() _gateway;
  final NotificationPolicyPort _policy;
  Future<NotificationsFacade>? _opening;
  NotificationStoreRepository? _outbox;

  PaymentNotificationStore(this._documents, this._gateway, this._policy);

  /// Outbox files whose withdrawal is still owed in this isolate, whatever
  /// store or facade instance failed it.
  static final Set<String> _owed = {};

  /// A withdrawal owed while the outbox location itself was unreadable:
  /// owed by every outbox of this isolate.
  static bool _owedEverywhere = false;

  /// Whether a withdrawal of the outbox in [documents] is still owed.
  static bool withdrawalOwed(String documents) =>
      _owedEverywhere || _owed.contains(_outboxPath(documents));

  static String _outboxPath(String documents) =>
      p.join(documents, paymentNotificationOutboxFilename);

  /// Confirms withdrawal before the first wallet session renders when
  /// Mirage is active or its state cannot be read.
  Future<Result<void, NotificationsFailure>> withdrawAtStartup({
    required Future<Result<bool, Failure>> Function() mirageActive,
  }) async {
    if (await mirageActive() case Ok(value: false)) return const Ok(null);

    var result = await withdrawAll();
    for (final delay in [250, 500]) {
      if (result is Ok) return result;
      await Future<void>.delayed(Duration(milliseconds: delay));
      result = await withdrawAll();
    }
    if (result is Err) log.warning('Startup notification withdrawal failed');
    return result;
  }

  /// The hook to call once a lock, a Mirage activation or a view switch is
  /// visible to the policy: see [NotificationsFacade.withdrawAll].
  ///
  /// 1. Removes what is on screen or scheduled through the platform alone,
  ///    before anything that can fail.
  /// 2. Enters the outbox's exclusive section, waiting up to [wait] for a
  ///    worker that holds it: a show that worker already authorized ends
  ///    first, and the withdrawal inside the section removes it again.
  ///    While it waits, it removes what is on screen every [retry].
  /// 3. Returns Ok only once the section withdrawal succeeded. Otherwise the
  ///    failure is reported and the store part stays owed in this isolate:
  ///    the next opening of this outbox withdraws before any other use.
  Future<Result<void, NotificationsFailure>> withdrawAll({
    Duration wait = NotificationsFacade.withdrawalWait,
    Duration retry = const Duration(milliseconds: 250),
  }) async {
    final platform = await _cancelOnPlatform();
    final String path;
    try {
      path = _outboxPath(await _documents());
    } on Exception {
      _owedEverywhere = true;
      log.warning('Notification withdrawal still owed category=location');
      return const Err(NotificationsStoreUnavailableFailure());
    }
    _owed.add(path);
    final deadline = DateTime.now().add(wait);
    while (true) {
      try {
        final facade = await open();
        // Opening already withdraws an owed outbox; otherwise withdraw now.
        if (_owed.contains(path) || _owedEverywhere) {
          if (await facade.withdrawAll(wait: retry) is Ok) _settled(path);
        }
        if (!_owed.contains(path) && !_owedEverywhere) {
          return platform == null ? const Ok(null) : Err(platform);
        }
      } on Exception {
        // The store cannot be opened yet: a worker may hold it.
      }
      if (DateTime.now().isAfter(deadline)) {
        log.warning('Notification withdrawal still owed category=storage');
        return const Err(NotificationsStoreUnavailableFailure());
      }
      // A worker may finish a show it authorized before the transition.
      await _cancelOnPlatform();
      await Future<void>.delayed(retry);
    }
  }

  static void _settled(String path) {
    _owed.remove(path);
    _owedEverywhere = false;
  }

  /// Every notification of the app, removed through the platform alone.
  /// Never throws: a failure is returned.
  Future<NotificationsFailure?> _cancelOnPlatform() async {
    try {
      return switch (await (await _gateway()).cancelAll()) {
        Ok() => null,
        Err(:final failure) => failure,
      };
    } on Exception {
      return const NotificationsGatewayFailure();
    }
  }

  Future<NotificationsFacade> open() async {
    final previous = _opening;
    if (previous != null) return previous;
    final opening = _open();
    _opening = opening;
    try {
      return await opening;
    } catch (_) {
      if (identical(_opening, opening)) _opening = null;
      rethrow;
    }
  }

  Future<NotificationsFacade> _open() async {
    final documents = await _documents();
    final gateway = await _gateway();
    // The foreground is the only creator of the store.
    final outbox = switch (openForegroundNotificationStore(
      p.join(documents, paymentNotificationOutboxFilename),
    )) {
      Ok(:final value) => value,
      Err() => throw const PaymentNotificationStoreUnavailable(),
    };
    _outbox = outbox;
    final facade = NotificationsFacade(
      outbox: outbox,
      gateway: gateway,
      policy: _policy,
    );
    // A withdrawal owed by an earlier failure is done before any other use.
    final path = _outboxPath(documents);
    if (_owed.contains(path) || _owedEverywhere) {
      // A short wait: opening never stalls on a worker; the facade keeps the
      // debt and withdraws first in its next section otherwise.
      final withdrawn = await facade.withdrawAll(
        wait: const Duration(milliseconds: 250),
      );
      if (withdrawn is Ok) {
        _settled(path);
      } else {
        log.warning('Notification withdrawal still owed category=storage');
      }
    }
    return facade;
  }

  Future<void> close() async {
    try {
      await _opening;
    } finally {
      await _outbox?.close();
      _outbox = null;
      _opening = null;
    }
  }
}
