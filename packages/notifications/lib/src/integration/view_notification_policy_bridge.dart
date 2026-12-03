import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import 'package:primitives/primitives.dart';

import '../domain/notification_owner.dart';
import '../domain/notifications_failure.dart';
import '../domain/ports/notification_policy_port.dart';

const _unavailable = NotificationsPolicyUnavailableFailure();
const _policyPortName = 'bull.foreground.notification_policy';

/// The foreground grant stays in its owning isolate. When that isolate dies,
/// its port can no longer grant permission and the background defaults locked.
final class ForegroundNotificationPolicyBridge {
  final ReceivePort _port;

  ForegroundNotificationPolicyBridge(NotificationPolicyPort policy)
    : _port = ReceivePort() {
    final registered = IsolateNameServer.registerPortWithName(
      _port.sendPort,
      _policyPortName,
    );
    if (!registered) {
      _port.close();
      throw StateError('Foreground notification policy already registered');
    }
    _port.listen((request) async {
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

  void close() {
    IsolateNameServer.removePortNameMapping(_policyPortName);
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
      return switch (await response.first.timeout(const Duration(seconds: 2))) {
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
