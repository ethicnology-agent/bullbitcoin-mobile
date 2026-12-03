import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import 'package:primitives/primitives.dart';

import '../domain/notification_owner.dart';
import '../domain/notifications_failure.dart';
import '../domain/ports/notification_policy_port.dart';

const _unavailable = NotificationsPolicyUnavailableFailure();
const _policyPortName = 'bull.foreground.notification_policy';
const _responseTimeout = Duration(seconds: 2);

/// The foreground grant stays in its owning isolate. When that isolate dies,
/// its port can no longer grant permission and the background defaults locked.
final class ForegroundNotificationPolicyBridge {
  final ReceivePort _port;

  ForegroundNotificationPolicyBridge._(
    this._port,
    NotificationPolicyPort policy,
  ) {
    _port.listen((request) async {
      if (request case [final SendPort probe]) {
        probe.send(true);
        return;
      }
      if (request case [
        final SendPort response,
        final String kind,
        final String id,
      ]) {
        final parent = kind == 'seed' ? Fingerprint.tryParse(id) : null;
        final owner = switch (kind) {
          'wallet' when id.isNotEmpty => WalletNotificationOwner(id),
          'seed' when parent != null => SeedNotificationOwner(parent),
          _ => null,
        };
        if (owner == null) {
          response.send(null);
          return;
        }
        final result = await policy.mayNotify(owner);
        response.send(switch (result) {
          Ok(:final value) => value,
          Err() => null,
        });
      }
    });
  }

  static Future<ForegroundNotificationPolicyBridge> open(
    NotificationPolicyPort policy,
  ) async {
    final port = ReceivePort();
    try {
      if (!_register(port.sendPort)) {
        final previous = IsolateNameServer.lookupPortByName(_policyPortName);
        if (previous != null) {
          if (await _responds(previous)) {
            throw StateError(
              'Foreground notification policy already registered',
            );
          }
          _removeIfCurrent(previous);
        }
        if (!_register(port.sendPort)) {
          throw StateError('Foreground notification policy already registered');
        }
      }
      return ForegroundNotificationPolicyBridge._(port, policy);
    } catch (_) {
      _removeIfCurrent(port.sendPort);
      port.close();
      rethrow;
    }
  }

  static bool _register(SendPort port) =>
      IsolateNameServer.registerPortWithName(port, _policyPortName);

  static Future<bool> _responds(SendPort port) async {
    final response = ReceivePort();
    try {
      port.send([response.sendPort]);
      return await response.first.timeout(_responseTimeout) == true;
    } on TimeoutException {
      return false;
    } finally {
      response.close();
    }
  }

  static void _removeIfCurrent(SendPort port) {
    if (IsolateNameServer.lookupPortByName(_policyPortName) == port) {
      IsolateNameServer.removePortNameMapping(_policyPortName);
    }
  }

  void close() {
    _removeIfCurrent(_port.sendPort);
    _port.close();
  }
}

final class BackgroundViewNotificationPolicy implements NotificationPolicyPort {
  final Future<Result<bool, Failure>> Function()? _readMirageActive;

  const BackgroundViewNotificationPolicy(this._readMirageActive);

  @override
  Future<Result<bool, NotificationsFailure>> mayNotify(
    NotificationOwner owner,
  ) async {
    final foreground = IsolateNameServer.lookupPortByName(_policyPortName);
    if (foreground == null) {
      final readMirageActive = _readMirageActive;
      if (readMirageActive == null) return const Err(_unavailable);
      final active = await readMirageActive();
      if (IsolateNameServer.lookupPortByName(_policyPortName) != null) {
        return const Ok(false);
      }
      return active.map((mirage) => !mirage).mapErr((_) => _unavailable);
    }
    final response = ReceivePort();
    try {
      foreground.send(switch (owner) {
        WalletNotificationOwner(:final walletId) => [
          response.sendPort,
          'wallet',
          walletId,
        ],
        SeedNotificationOwner(:final parent) => [
          response.sendPort,
          'seed',
          parent.hex,
        ],
      });
      return switch (await response.first.timeout(_responseTimeout)) {
        true
            when IsolateNameServer.lookupPortByName(_policyPortName) !=
                foreground =>
          const Ok(false),
        final bool allowed => Ok(allowed),
        _ => const Err(_unavailable),
      };
    } on TimeoutException {
      return const Err(_unavailable);
    } finally {
      response.close();
    }
  }
}
