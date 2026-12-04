import 'dart:io';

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
