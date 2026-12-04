import 'dart:io';

import 'package:legacy_storage/coordination.dart' show LifecycleAdmission;
import 'package:primitives/primitives.dart';

import '../data/data.dart' show InventoryStore;

/// Drops every PIN and the attempt state of the inventory in [file], as a
/// reinstall restored from backup would leave them. No operation removes a
/// PIN; this is for tests that need an unprotected inventory again, through
/// their own connection to the file.
Future<void> dropProtection({
  required File file,
  required LifecycleAdmission admission,
}) async {
  final opened = await InventoryStore.open(file, admission, existing: true);
  switch (opened) {
    case Err(:final failure):
      throw StateError('inventory unavailable: ${failure.runtimeType}');
    case Ok(value: final store):
      try {
        await store.database.transaction(() async {
          await store.database.customStatement(
            'UPDATE views SET credential_id = NULL',
          );
          await store.database.customStatement('DELETE FROM credentials');
          await store.database.customStatement(
            'UPDATE access_state SET failed_attempts = 0, locked_until = NULL, '
            'cooldown_ms = 0, cooldown_boot_ms = NULL, cooldown_boot_id = NULL, '
            'decay_boot_ms = NULL, decay_boot_id = NULL',
          );
        });
      } finally {
        await store.close();
      }
  }
}
