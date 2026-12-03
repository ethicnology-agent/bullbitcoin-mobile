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

  /// Whether a withdrawal of the outbox in [documents] is still owed.
  static bool withdrawalOwed(String documents) =>
      _owed.contains(_outboxPath(documents));

  static String _outboxPath(String documents) =>
      p.join(documents, paymentNotificationOutboxFilename);

  /// The hook to call once a lock, a Mirage activation or a view switch is
  /// visible to the policy: see [NotificationsFacade.withdrawAll].
  ///
  /// The notifications already on screen or scheduled are removed first,
  /// through the platform alone, even when the store cannot be opened. The
  /// store part (pending aggregates, and the section that orders it with
  /// every show) is then owed until it succeeds: a failure is reported, and
  /// the next opening of this outbox in this isolate withdraws first.
  Future<Result<void, NotificationsFailure>> withdrawAll() async {
    final String path;
    try {
      path = _outboxPath(await _documents());
    } on Exception {
      return const Err(NotificationsStoreUnavailableFailure());
    }
    _owed.add(path);
    NotificationsFailure? platform;
    try {
      final cancelled = await (await _gateway()).cancelAll();
      if (cancelled case Err(:final failure)) platform = failure;
    } on Exception {
      platform = const NotificationsGatewayFailure();
    }
    final Result<void, NotificationsFailure> stored;
    try {
      stored = await (await open()).withdrawAll();
    } on Exception {
      log.warning('Notification withdrawal still owed category=storage');
      return const Err(NotificationsStoreUnavailableFailure());
    }
    if (stored is Ok) _owed.remove(path);
    if (stored case Err(:final failure)) return Err(failure);
    return platform == null ? const Ok(null) : Err(platform);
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
    if (_owed.contains(path)) {
      if (await facade.withdrawAll() is Ok) {
        _owed.remove(path);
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
