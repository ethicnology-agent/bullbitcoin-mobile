import 'dart:async';
import 'dart:isolate';
import 'dart:io';
import 'dart:ui';

import 'package:bull_ark/ark_setup.dart' show ArkViewScope;
import 'package:bull_ark/bull_ark.dart'
    show ArkFailure, ArkFeatureStorageFailure;
import 'package:legacy_storage/coordination.dart' show RuntimeAdmission;
import 'package:notifications/notifications.dart';
import 'package:notifications/setup.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart' show FetchSecretFailure, SecretFailure;
import 'package:secrets/storage.dart';

final class ViewNotificationPolicy implements NotificationPolicyPort {
  final ActiveViewScope _scope;

  const ViewNotificationPolicy(this._scope);

  @override
  Future<Result<bool, NotificationsFailure>> mayNotify(
    NotificationOwner owner,
  ) async {
    final view = _scope.capture();
    if (view != null) {
      final membership = switch (owner) {
        WalletNotificationOwner(:final walletId) => view.holdsWallet(walletId),
        SeedNotificationOwner(:final parent) => view.holdsSeed(parent),
      };
      return (await membership).mapErr((_) => _unavailable);
    }
    final active = await _scope.mirageActive();
    if (_scope.capture() != null) return const Ok(false);
    return active.map((mirage) => !mirage).mapErr((_) => _unavailable);
  }
}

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
  final Future<Result<bool, SecretFailure>> Function() _readMirageActive;

  const BackgroundViewNotificationPolicy(this._readMirageActive);

  static Future<BackgroundViewNotificationPolicy> open({
    required File file,
    required RuntimeAdmission? admission,
    required void Function(Future<void> Function()) onClose,
  }) async {
    if (admission != null) {
      final opened = await BackgroundWalletDescriptors.open(
        file: file,
        admission: admission,
      );
      if (opened case Ok(:final value)) {
        onClose(value.close);
        return BackgroundViewNotificationPolicy(value.mirageActive);
      }
    }
    return BackgroundViewNotificationPolicy(
      () async => const Err(FetchSecretFailure()),
    );
  }

  @override
  Future<Result<bool, NotificationsFailure>> mayNotify(
    NotificationOwner owner,
  ) async {
    final foreground = IsolateNameServer.lookupPortByName(_policyPortName);
    if (foreground == null) {
      final active = await _readMirageActive();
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

final class SecretsArkViewScope implements ArkViewScope {
  final ActiveViewScope _scope;

  const SecretsArkViewScope(this._scope);

  @override
  Future<Result<Object, ArkFailure>> session() async {
    final view = _scope.capture();
    return view == null
        ? const Err(ArkFeatureStorageFailure())
        : Ok(view.token);
  }

  @override
  Future<Result<bool, ArkFailure>> holdsSeed(Fingerprint parent) async {
    final view = _scope.capture();
    if (view == null) return const Err(ArkFeatureStorageFailure());
    return (await view.holdsSeed(parent))
        .mapErr((_) => const ArkFeatureStorageFailure());
  }
}
