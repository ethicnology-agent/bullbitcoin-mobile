import 'package:drift/drift.dart' show Variable;
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import 'secrets_database.dart';

/// Schema v1 is unpublished, and files written by earlier development builds
/// keep `user_version` 1 without `last_view_id` (D102), `mirage_active`,
/// `decay_boot_ms`, `cooldown_ms`, `cooldown_boot_ms` or the boot identifiers.
///
/// Only the foreground app adapts such a file: a WorkManager task that opened
/// it first would migrate alongside the app, which the storage rules forbid.
/// A background opener therefore asks [hasCurrentV1Shape] and refuses a file
/// that has not been adapted yet.
Future<bool> hasCurrentV1Shape(SecretsDatabase database) async {
  final table = await database
      .customSelect(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' "
        "AND name = 'access_state'",
      )
      .get();
  if (table.isEmpty) return true;
  for (final column in _columns) {
    if (!await _hasColumn(database, column.name)) return false;
  }
  return true;
}

/// Adds each missing column once, under the admission the foreground opener
/// already holds. Nothing is reset. A column and the data change it brings
/// commit together, so a step interrupted half-way is redone in full and a
/// step already done is skipped. Another foreground connection may add a
/// column first: that leaves the guard satisfied, and a busy file is retried
/// a few times before the contention is reported.
Future<void> adaptEarlyV1Shape(SecretsDatabase database) async {
  for (final column in _columns) {
    await _addOnce(database, column);
  }
}

typedef _Column = ({String name, String definition, String? backfill});

const List<_Column> _columns = [
  (name: 'last_view_id', definition: 'last_view_id TEXT', backfill: null),
  (
    name: 'mirage_active',
    definition:
        'mirage_active INTEGER NOT NULL DEFAULT 0 '
        'CHECK ("mirage_active" IN (0, 1))',
    // A file whose views already hold two protections was in Mirage before
    // the flag existed.
    backfill:
        'UPDATE access_state SET mirage_active = 1 WHERE '
        '(SELECT COUNT(*) FROM views WHERE credential_id IS NOT NULL) >= 2',
  ),
  // Failures counted before the column existed start to be forgotten from
  // the first reading after it.
  (name: 'decay_boot_ms', definition: 'decay_boot_ms INTEGER', backfill: null),
  // An earned wait recorded before these columns existed is read from its
  // deadline and attempt count, as before.
  (name: 'cooldown_ms', definition: 'cooldown_ms INTEGER', backfill: null),
  (
    name: 'cooldown_boot_ms',
    definition: 'cooldown_boot_ms INTEGER',
    backfill: null,
  ),
  // A reading without its boot is compared as from an unknown boot.
  (name: 'decay_boot_id', definition: 'decay_boot_id TEXT', backfill: null),
  (
    name: 'cooldown_boot_id',
    definition: 'cooldown_boot_id TEXT',
    backfill: null,
  ),
];

Future<bool> _hasColumn(SecretsDatabase database, String name) async =>
    (await database
            .customSelect(
              "SELECT 1 FROM pragma_table_info('access_state') WHERE name = ?",
              variables: [Variable(name)],
            )
            .get())
        .isNotEmpty;

Future<void> _addOnce(SecretsDatabase database, _Column column) async {
  for (var attempt = 0; ; attempt++) {
    try {
      await database.transaction(() async {
        if (await _hasColumn(database, column.name)) return;
        await database.customStatement(
          'ALTER TABLE access_state ADD COLUMN ${column.definition}',
        );
        final backfill = column.backfill;
        if (backfill != null) await database.customStatement(backfill);
      });
      return;
    } on SqliteException catch (error) {
      if (error.message.contains('duplicate column')) return;
      final code = error.extendedResultCode & 0xff;
      final busy = code == 5 || code == 6;
      if (!busy || attempt >= 8) rethrow;
      await Future<void>.delayed(Duration(milliseconds: 25 * (attempt + 1)));
    }
  }
}
