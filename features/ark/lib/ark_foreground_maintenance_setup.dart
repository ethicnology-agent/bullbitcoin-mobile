/// Foreground setup for durable Ark safety reminders and renewal.
library;

import 'dart:io';
import 'dart:ui';

import 'package:ark/ark.dart';
import 'package:ark/ark_setup.dart';
import 'package:notifications/notifications.dart'
    show ScheduledNotificationPort;
import 'package:primitives/primitives.dart';

import 'ark_maintenance_setup.dart';
import 'ark_notification_setup.dart';
import 'src/data/ark_exit_notifier.dart';
import 'src/domain/ark_exit_funding.dart';
import 'src/domain/ark_failure.dart';
import 'src/domain/ark_reserve_top_up_port.dart';
import 'src/domain/ark_expiry_warning.dart';
import 'src/domain/repositories/ark_reminder_repository.dart';
import 'src/domain/repositories/ark_account_registry_repository.dart';

final class ArkForegroundMaintenance {
  final SqliteArkReminderRepository? _reminders;
  final ArkMaintenance _maintenance;
  final Set<Future<Result<void, ArkFailure>>> _active = {};
  bool _closing = false;

  /// Whether previously stored notifications were successfully restored.
  final bool remindersReady;

  ArkForegroundMaintenance._(
    this._reminders,
    this._maintenance,
    this.remindersReady,
  );

  /// The caller retains the client and registry until this pass and close end.
  Future<Result<void, ArkFailure>> run(ArkAccountId account) async {
    if (_closing) return const Err(ArkServiceUnavailableFailure());
    final pass = _maintenance.runForeground(account);
    _active.add(pass);
    try {
      return await pass;
    } finally {
      _active.remove(pass);
    }
  }

  /// The exit lane alone, for a host polling while an exit is under way.
  Future<Result<void, ArkFailure>> runExits(ArkAccountId account) async {
    if (_closing) return const Err(ArkServiceUnavailableFailure());
    final pass = _maintenance.runExits(account);
    _active.add(pass);
    try {
      return await pass;
    } finally {
      _active.remove(pass);
    }
  }

  Future<void> close() async {
    _closing = true;
    try {
      await Future.wait(_active.toList());
    } finally {
      await _reminders?.close();
    }
  }
}

/// M5 in the foreground: once the locked background veto holds, withdraws at
/// once the reminder alarms [permitsParent] now refuses and every Ark exit
/// notice already shown, arming and posting nothing. It opens its own ledger
/// connections beside an open runtime's; a busy ledger is an error the caller
/// retries. Initializing the plugin with English copy renames no channel: an
/// Android channel is created or updated only when a notification is shown or
/// scheduled, which this never does. [notifications] replaces the plugin in
/// tests.
Future<Result<void, ArkFailure>> withdrawArkUnderVeto({
  required String directory,
  required Future<bool> Function(Fingerprint parent) permitsParent,
  ScheduledNotificationPort? notifications,
}) async {
  const locale = Locale('en');
  final port =
      notifications ??
      switch (await initializeArkNotifications(locale)) {
        Ok(:final value) => value,
        Err() => unavailableArkNotifications(),
      };
  final reminders = await _withdrawRefusedReminders(
    path: '$directory/reminders.sqlite',
    permitsParent: permitsParent,
    notifications: port,
    locale: locale,
  );
  try {
    await ArkExitNotifier.withdrawAll(
      path: '$directory/exit-notices.sqlite',
      notifications: port,
    );
  } on Exception {
    return const Err(ArkFeatureStorageFailure());
  }
  return reminders;
}

/// A ledger never created has nothing armed.
Future<Result<void, ArkFailure>> _withdrawRefusedReminders({
  required String path,
  required Future<bool> Function(Fingerprint parent) permitsParent,
  required ScheduledNotificationPort notifications,
  required Locale locale,
}) async {
  if (!File(path).existsSync()) return const Ok(null);
  final copy = arkExpiryCopy(locale);
  switch (SqliteArkReminderRepository.open(
    path: path,
    notifications: notifications,
    title: copy.title,
    body: copy.body,
    foreground: true,
    initializeNew: false,
    permitsParent: permitsParent,
  )) {
    case Err(:final failure):
      return Err(failure);
    case Ok(:final value):
      try {
        return await value.withdrawRefused();
      } finally {
        await value.close();
      }
  }
}

/// [initializeNew] requires explicit first-setup authority. Restarting an
/// established installation must use false and cannot recreate a lost ledger.
Future<Result<ArkForegroundMaintenance, ArkFailure>>
openArkForegroundMaintenance({
  required String path,
  required Locale locale,
  required ArkClient client,
  required ArkAccountRegistryRepository accounts,
  required bool initializeNew,
  required Future<bool> Function(Fingerprint parent) permitsParent,
  ArkReserveTopUpPort? exitTopUp,
  ArkExitFunding? exitFunding,
}) async {
  final copy = arkExpiryCopy(locale);
  final initialized = await initializeArkNotifications(locale);
  final notification = switch (initialized) {
    Ok(:final value) => value,
    Err() => unavailableArkNotifications(),
  };
  final opened = SqliteArkReminderRepository.open(
    path: path,
    notifications: notification,
    title: copy.title,
    body: copy.body,
    foreground: true,
    initializeNew: initializeNew,
    permitsParent: permitsParent,
  );
  SqliteArkReminderRepository? store;
  ArkReminderRepository reminders = const _UnavailableReminders();
  var ready = false;
  if (opened case Ok(:final value)) {
    store = value;
    reminders = value;
    final restored = await value.reapplyStored();
    ready = initialized is Ok && restored is Ok;
  }
  return Ok(
    ArkForegroundMaintenance._(
      store,
      ArkMaintenance(
        client: client,
        reminders: reminders,
        accounts: accounts,
        budget: const ArkUnlimitedStageBudget(),
        exitTopUp: exitTopUp,
        exitFunding: exitFunding,
      ),
      ready,
    ),
  );
}

final class _UnavailableReminders implements ArkReminderRepository {
  const _UnavailableReminders();

  @override
  Future<Result<void, ArkFailure>> reconcile({
    required ArkAccountId account,
    required ArkExpiryWarning? warning,
    required bool authoritativeEmpty,
    required int revision,
    required int tipHeight,
    ArkReminderPolicyEvidence? policyEvidence,
  }) async => const Err(ArkFeatureStorageFailure());
}
