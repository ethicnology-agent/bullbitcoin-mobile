import 'dart:io';

import 'package:bull_ark/ark_setup.dart' show ArkViewScope;
import 'package:bull_ark/bull_ark.dart'
    show ArkFailure, ArkFeatureStorageFailure;
import 'package:legacy_storage/coordination.dart' show RuntimeAdmission;
import 'package:notifications/setup.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart';

ViewNotificationPolicy<ActiveView> viewNotificationPolicy(
  ActiveViewScope scope,
) => ViewNotificationPolicy(
  capture: scope.capture,
  holdsWallet: (view, walletId) => view.holdsWallet(walletId),
  holdsSeed: (view, parent) => view.holdsSeed(parent),
  readMirageActive: scope.mirageActive,
);

Future<BackgroundViewNotificationPolicy> openBackgroundNotificationPolicy({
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
  return const BackgroundViewNotificationPolicy(null);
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
