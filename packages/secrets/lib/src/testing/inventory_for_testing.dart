import 'dart:io';

import 'package:legacy_storage/coordination.dart';
import 'package:primitives/primitives.dart';

import 'package:secrets/migration.dart' show SecretsImport;
import 'package:secrets/storage.dart'
    show InstallationWideStores, SecretsInventory, SessionAuthority;

import 'fake_secure_storage_platform.dart';

/// A real, fresh inventory in [directory] for a consumer's test, holding no
/// secret. With [protected] its only view gets the PIN `1234` and the session
/// stays unlocked, which turns the installation-wide stores off in a build
/// with multiple views and leaves them on in any other build. [close] releases
/// the file; the caller deletes [directory].
Future<({SecretsInventory inventory, Future<void> Function() close})>
openInventoryForTesting(Directory directory, {bool protected = false}) async {
  FakeSecureStoragePlatform().install();
  final file = File('${directory.path}/secrets.sqlite');
  final gate = NativeFileGate(File('${directory.path}/gate'));
  final exclusive = await gate.acquire(
    exclusive: true,
    timeout: Duration.zero,
  ) as ExclusiveAdmission;
  try {
    final owner = switch (await SecretsImport(file: file)
        .prepare(exclusive, OwnerOrigin.fresh)) {
      Ok(:final value) => value,
      Err(:final failure) => throw StateError('prepare: $failure'),
    };
    if (await owner.initializeFresh() case Err(:final failure)) {
      throw StateError('initialize: $failure');
    }
    if (await owner.close() case Err(:final failure)) {
      throw StateError('close: $failure');
    }
  } finally {
    await exclusive.close();
  }
  final admission = await gate.acquire(
    exclusive: false,
    timeout: Duration.zero,
  ) as RuntimeAdmission;
  final inventory = switch (await SecretsInventory.open(
    file: file,
    admission: admission,
    authority: SessionAuthority(),
  )) {
    Ok(:final value) => value,
    Err(:final failure) => throw StateError('open: $failure'),
  };
  if (protected) {
    if (await inventory.setCredential('1234') case Err(:final failure)) {
      throw StateError('protect: $failure');
    }
  }
  return (
    inventory: inventory,
    close: () async {
      await inventory.close();
      await admission.close();
    },
  );
}

/// Installation-wide stores answering [off] and never changing, for a consumer
/// test that does not exercise the predicate itself.
final class FixedInstallationWideStores implements InstallationWideStores {
  final bool _off;

  const FixedInstallationWideStores({this._off = false});

  @override
  Future<bool> off() async => _off;

  @override
  Stream<bool> get changes => const Stream.empty();
}
