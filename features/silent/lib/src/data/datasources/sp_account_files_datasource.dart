import 'dart:convert';
import 'dart:io';

import 'package:silent/src/data/sp_storage_names.dart';
import 'package:bull_logger/bull_logger.dart';
import 'package:path_provider/path_provider.dart';

/// The Silent Payments account directory on disk.
///
/// Wraps `dart:io` and `path_provider`. Every method throws on failure; the
/// repository is the try/catch boundary that turns that into a failure. All
/// file work is async: a recursive delete of the account dir moves hundreds of
/// MB and would otherwise block the UI isolate.
class SpAccountFilesDatasource {
  /// Name suffix of a backup dir, followed by the microsecond timestamp that
  /// makes it unique and orders backups.
  static const String _backupSuffix = '.backup-';

  /// Name suffix of a backup being deleted, followed by its owner's
  /// fingerprint and a timestamp. A backup is renamed to it before the
  /// recursive delete, so its owner stays readable from the name until the
  /// last byte is gone, even if the process dies mid-delete.
  static const String _tombstoneSuffix = '.deleting-';

  /// Backup dir a recreate moved the account aside to, so a failed create can
  /// be rolled back. Set by [backupAccountDir], cleared by restore/discard.
  Directory? _recreateBackupDir;

  Future<String> dataDir() async {
    final appDocsDir = await getApplicationDocumentsDirectory();
    return appDocsDir.path;
  }

  /// The pending-scan marker, or null when there is none.
  ///
  /// Throws [FormatException] when the file exists but does not hold this
  /// version's shape: the caller owns the decision to delete it.
  Future<({int? startHeight, bool isPaused})?> readPendingScan(
    String dataDir,
  ) async {
    final file = _pendingScanFile(dataDir);
    final String raw;
    try {
      raw = await file.readAsString();
    } on PathNotFoundException {
      // Only a missing file is evidence that there is nothing to resume.
      return null;
    }
    final data = jsonDecode(raw);
    if (data
        case {'startHeight': final int? height, 'isPaused': final bool paused}
        when height == null || height >= 0) {
      return (startHeight: height, isPaused: paused);
    }
    throw const FormatException('Invalid pending Silent Payments scan');
  }

  /// Replace the pending-scan marker, or delete it when [pending] is null.
  ///
  /// Written to a sibling temp file and renamed, so a process death mid-write
  /// leaves either the previous marker or the new one, never a truncated file.
  Future<void> writePendingScan(
    String dataDir,
    ({int? startHeight, bool isPaused})? pending,
  ) async {
    final file = _pendingScanFile(dataDir);
    if (pending == null) {
      if (await file.exists()) await file.delete();
      return;
    }
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({
        'startHeight': pending.startHeight,
        'isPaused': pending.isPaused,
      }),
      flush: true,
    );
    await temporary.rename(file.path);
  }

  File _pendingScanFile(String dataDir) => File(
    '$dataDir/${SpStorageNames.accountName}/${SpStorageNames.pendingScanFile}',
  );

  Future<bool> accountDirExists() async => (await _accountDir()).exists();

  Future<bool> hasRevokedSentinel() async =>
      _sentinelFile(await _accountDir()).exists();

  /// Write the `.revoked` sentinel into the account dir. With [skipIfPresent]
  /// it leaves an existing sentinel untouched (the partial-delete recovery).
  Future<void> writeRevokedSentinel({bool skipIfPresent = false}) async {
    final sentinel = _sentinelFile(await _accountDir());
    if (skipIfPresent && await sentinel.exists()) return;
    final timestamp = DateTime.now().toUtc().toIso8601String();
    await sentinel.writeAsString('revoked-at: $timestamp\n', flush: true);
  }

  /// Recursively delete the account dir. No-op when it is already gone.
  Future<void> deleteAccountDir() async {
    final accountDir = await _accountDir();
    if (await accountDir.exists()) {
      await accountDir.delete(recursive: true);
    }
  }

  /// Move the account dir aside to a fresh backup, recording [owner] inside it
  /// first so the record travels with the files. Returns whether one was
  /// taken; false when there is no account dir.
  Future<bool> backupAccountDir({required String owner}) async {
    final accountDir = await _accountDir();
    if (!await accountDir.exists()) {
      _recreateBackupDir = null;
      return false;
    }
    await File('${accountDir.path}/${SpStorageNames.ownerFile}')
        .writeAsString(owner, flush: true);
    final backupDir = Directory(
      '${accountDir.path}$_backupSuffix${DateTime.now().microsecondsSinceEpoch}',
    );
    await accountDir.rename(backupDir.path);
    _recreateBackupDir = backupDir;
    return true;
  }

  /// Delete the (partial) account dir, then put the backup back in its place.
  /// Returns whether a backup was restored.
  Future<bool> restoreAccountDir() async {
    final accountDir = await _accountDir();
    if (await accountDir.exists()) {
      await accountDir.delete(recursive: true);
    }
    final backupDir = _recreateBackupDir;
    if (backupDir == null || !await backupDir.exists()) return false;
    await backupDir.rename(accountDir.path);
    _recreateBackupDir = null;
    return true;
  }

  /// Drop the backup after a recreate succeeded. Returns whether the backup is
  /// gone; false when the delete failed, so the caller can report it.
  Future<bool> discardBackup() async {
    final backupDir = _recreateBackupDir;
    _recreateBackupDir = null;
    if (backupDir == null || !await backupDir.exists()) return true;
    try {
      await backupDir.delete(recursive: true);
      return true;
    } on FileSystemException catch (e) {
      log.warning('SpAccountFiles: backup discard failed: $e');
      return false;
    }
  }

  /// Backup dirs sitting next to the account dir, newest first.
  Future<List<Directory>> findOrphanBackups() async {
    final root = Directory(await dataDir());
    if (!await root.exists()) return const [];
    final prefix = '${SpStorageNames.accountName}$_backupSuffix';
    final found = <(int, Directory)>[];
    await for (final entry in root.list(followLinks: false)) {
      if (entry is! Directory) continue;
      final name = entry.path.split(Platform.pathSeparator).last;
      if (!name.startsWith(prefix)) continue;
      final stamp = int.tryParse(name.substring(prefix.length));
      if (stamp == null) continue;
      found.add((stamp, entry));
    }
    found.sort((a, b) => b.$1.compareTo(a.$1));
    return [for (final (_, dir) in found) dir];
  }

  /// The seed recorded in [backup], or null when it has no record.
  Future<String?> _ownerOf(Directory backup) async {
    final record = File('${backup.path}/${SpStorageNames.ownerFile}');
    return await record.exists() ? record.readAsString() : null;
  }

  /// Backups recorded for [owner], newest first. Backups of another seed or
  /// without a record are never part of it.
  Future<List<Directory>> _backupsOf(String owner) async => [
    for (final backup in await findOrphanBackups())
      if (await _ownerOf(backup) == owner) backup,
  ];

  /// Self-heal a recreate that died between the backup and the create: with no
  /// account dir, move the newest backup recorded for [owner] back into place
  /// and delete that owner's older ones. Returns whether one was adopted.
  /// Backups of another seed or without a record are left untouched.
  Future<bool> adoptNewestBackup({required String owner}) async {
    final accountDir = await _accountDir();
    if (await accountDir.exists()) return false;
    final backups = await _backupsOf(owner);
    if (backups.isEmpty) return false;
    await backups.first.rename(accountDir.path);
    _recreateBackupDir = null;
    for (final stale in backups.skip(1)) {
      await stale.delete(recursive: true);
    }
    return true;
  }

  /// Backups a revoke of [owner] may remove: those recorded for it, and those
  /// without a record, which inside a known revoke are its residue. Backups
  /// recorded for another seed are never part of it.
  Future<List<Directory>> _revokeResidueOf(String owner) async => [
    for (final backup in await findOrphanBackups())
      if (await _ownerOf(backup) case final recorded
          when recorded == null || recorded == owner)
        backup,
  ];

  /// Backups whose delete was interrupted, with the owner from their name.
  Future<List<(String, Directory)>> _tombstones() async {
    final root = Directory(await dataDir());
    if (!await root.exists()) return const [];
    final prefix = '${SpStorageNames.accountName}$_tombstoneSuffix';
    return [
      await for (final entry in root.list(followLinks: false))
        if (entry is Directory)
          if (entry.path.split(Platform.pathSeparator).last case final name
              when name.startsWith(prefix))
            (name.substring(prefix.length).split('-').first, entry),
    ];
  }

  /// Whether a backup a revoke of [owner] would remove is on disk, an
  /// interrupted delete of one included; any backup at all when [owner] is
  /// null.
  Future<bool> hasBackups({String? owner}) async {
    if (owner == null) {
      return (await findOrphanBackups()).isNotEmpty ||
          (await _tombstones()).isNotEmpty;
    }
    return (await _revokeResidueOf(owner)).isNotEmpty ||
        (await _tombstones()).any((t) => t.$1 == owner);
  }

  /// Delete the backups a revoke of [owner] may remove, finishing any of its
  /// interrupted deletes. Each is first renamed to a tombstone naming [owner],
  /// so a delete cut short still says whose files remain. Backups of another
  /// seed stay.
  Future<void> deleteOrphanBackups({required String owner}) async {
    _recreateBackupDir = null;
    final root = await dataDir();
    for (final backup in await _revokeResidueOf(owner)) {
      final tombstone = Directory(
        '$root/${SpStorageNames.accountName}$_tombstoneSuffix$owner-'
        '${DateTime.now().microsecondsSinceEpoch}',
      );
      await backup.rename(tombstone.path);
      await tombstone.delete(recursive: true);
    }
    for (final (recorded, tombstone) in await _tombstones()) {
      if (recorded == owner) await tombstone.delete(recursive: true);
    }
  }

  /// Delete every advisory lock left in the account dir. A lock that cannot be
  /// deleted is logged, not fatal: the create reports the real failure.
  Future<void> clearStaleLocks() async {
    final accountDir = await _accountDir();
    for (final name in SpStorageNames.lockFiles) {
      final lock = File('${accountDir.path}/$name');
      if (!await lock.exists()) continue;
      try {
        await lock.delete();
      } catch (e) {
        log.warning('SpAccountFiles: stale lock delete failed ($name): $e');
      }
    }
  }

  Future<Directory> _accountDir() async =>
      Directory('${await dataDir()}/${SpStorageNames.accountName}');

  File _sentinelFile(Directory accountDir) =>
      File('${accountDir.path}/${SpStorageNames.revokedSentinelFile}');
}
