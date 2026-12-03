import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:primitives/primitives.dart';
import 'package:sqlite3/sqlite3.dart';

import '../domain/local_notification.dart';
import '../domain/notification_owner.dart';
import 'notification_owner_mapper.dart';
import '../domain/notifications_failure.dart';
import '../domain/observation.dart';
import '../domain/repositories/notification_store_repository.dart';

/// The notification store: observed payment identities per topic, and the
/// aggregates waiting to be shown. Both transactions that matter, observation
/// plus aggregate and delivery claim, are in this file.
final class SqliteNotificationStoreRepository
    implements NotificationStoreRepository {
  /// Unpublished: a single CREATE, no migration.
  static const schemaVersion = 1;

  /// Platform IDs are positive 31-bit integers, allocated once each.
  static const maxPlatformId = 0x7fffffff;

  /// Rows per INSERT, far below SQLite's bound on statement parameters.
  static const _batchSize = 200;

  final Database _database;
  final Duration claimLease;

  /// How long a write waits for another isolate's section to end.
  static const busyWait = Duration(seconds: 5);

  /// The store file, shared by every connection of every isolate.
  final String _file;
  bool _closed = false;

  /// Marks the zone of this connection's exclusive section, so only the
  /// section's own calls run inside it; concurrent callers wait their turn.
  late final Object _section = Object();

  /// One queue per store file and isolate: connections of one isolate wait
  /// for each other here, never inside SQLite's busy handler, which would
  /// block the isolate that holds the section.
  static final Map<String, Future<void>> _queues = {};

  SqliteNotificationStoreRepository._(
    this._database,
    this.claimLease,
    String path,
  ) : _file = File(path).absolute.path;

  /// Foreground only: creates the store on first use, or checks its version.
  static Result<SqliteNotificationStoreRepository, NotificationsFailure>
  openForeground(
    String path, {
    Duration claimLease = const Duration(minutes: 5),
  }) => _open(path, create: true).map(
    (database) =>
        SqliteNotificationStoreRepository._(database, claimLease, path),
  );

  /// Background: opens a store the foreground created, never creating or
  /// migrating one. An absent, older or newer store is refused.
  static Result<SqliteNotificationStoreRepository, NotificationsFailure>
  openExisting(
    String path, {
    Duration claimLease = const Duration(minutes: 5),
  }) => _open(path, create: false).map(
    (database) =>
        SqliteNotificationStoreRepository._(database, claimLease, path),
  );

  static Result<Database, NotificationsFailure> _open(
    String path, {
    required bool create,
  }) {
    final Database database;
    try {
      if (create) Directory(File(path).parent.path).createSync(recursive: true);
      // Without the create flag, opening a missing file fails here.
      database = sqlite3.open(
        path,
        mode: create ? OpenMode.readWriteCreate : OpenMode.readWrite,
      );
    } on Exception {
      return const Err(NotificationsStoreUnavailableFailure());
    }
    try {
      // Opening waits briefly; afterwards SQLite never blocks the isolate:
      // every write retries asynchronously (see _begin).
      database.execute('PRAGMA busy_timeout = 100');
      // One transaction: the version read and the creation cannot race
      // another connection opening the same new file.
      database.execute('BEGIN IMMEDIATE');
      final version =
          database.select('PRAGMA user_version').single['user_version'] as int;
      final empty = database.select('SELECT 1 FROM sqlite_master').isEmpty;
      if (create && version == 0 && empty) {
        _create(database);
      } else if (version != schemaVersion) {
        database.execute('ROLLBACK');
        database.close();
        return Err(NotificationsStoreVersionFailure(version));
      }
      database.execute('COMMIT');
      database.execute('PRAGMA busy_timeout = 0');
      return Ok(database);
    } on SqliteException {
      _rollback(database);
      database.close();
      return const Err(NotificationsStorageFailure());
    }
  }

  static void _create(Database database) {
    database.execute('''
      CREATE TABLE topics (
        topic_id TEXT PRIMARY KEY,
        initialized_at INTEGER NOT NULL
      )''');
    database.execute('''
      CREATE TABLE observed_events (
        topic_id TEXT NOT NULL,
        event_id TEXT NOT NULL,
        PRIMARY KEY (topic_id, event_id)
      )''');
    database.execute('''
      CREATE TABLE outbox (
        event_id TEXT PRIMARY KEY,
        topic_id TEXT NOT NULL,
        owner TEXT NOT NULL,
        platform_id INTEGER NOT NULL UNIQUE,
        title TEXT NOT NULL,
        body TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        state TEXT NOT NULL
          CHECK (state IN ('pending', 'delivering', 'cancel_owed')),
        claim_token TEXT,
        claimed_until INTEGER
      )''');
    // One row: the next platform ID. It only grows, so a delivered
    // notification still on screen is never replaced by a new one.
    database.execute('''
      CREATE TABLE platform_ids (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        next_id INTEGER NOT NULL
      )''');
    database.execute('INSERT INTO platform_ids (id, next_id) VALUES (1, 1)');
    database.execute('PRAGMA user_version = $schemaVersion');
  }

  @override
  Future<Result<int, NotificationsFailure>> reservePlatformId() async =>
      _transaction(_allocatePlatformId);

  @override
  Future<Result<void, NotificationsFailure>> recordForeground(
    Observation observation,
  ) async => _transaction(() {
    // The first complete foreground observation initializes the topic, even
    // with no event: its history is a silent baseline. Later ones only add
    // the events they see, so the app never announces what it showed.
    _insertEvents(observation);
    _database.execute(
      'INSERT OR IGNORE INTO topics (topic_id, initialized_at) VALUES (?, ?)',
      [observation.topicId, _nowMs()],
    );
    // Rule P2: keep a pending aggregate until delivery, even if the app has
    // shown its payments. A sync is not a consultation. Deleting pending
    // aggregates here could also remove one created in the background after
    // this foreground observation's snapshot.
  });

  @override
  Future<Result<BackgroundObservation, NotificationsFailure>> recordBackground(
    Observation observation,
    LocalNotification Function(List<String> newEventIds)? aggregate, {
    required NotificationOwner owner,
  }) async => _transaction(() {
    final initialized = _database.select(
      'SELECT 1 FROM topics WHERE topic_id = ?',
      [observation.topicId],
    );
    // Never a baseline taken behind the user's back.
    if (initialized.isEmpty) return BackgroundObservation.topicNotInitialized;
    final inserted = _insertEvents(observation);
    if (inserted.isEmpty) return BackgroundObservation.nothingNew;
    if (aggregate == null) return BackgroundObservation.recordedSilently;
    final notification = aggregate(List.unmodifiable(inserted));
    _database.execute(
      '''INSERT INTO outbox
         (event_id, topic_id, owner, platform_id, title, body, created_at,
          state)
         VALUES (?, ?, ?, ?, ?, ?, ?, 'pending')''',
      [
        notification.eventId,
        observation.topicId,
        NotificationOwnerMapper.encode(owner),
        _allocatePlatformId(),
        notification.title,
        notification.body,
        notification.createdAt.toUtc().millisecondsSinceEpoch,
      ],
    );
    return BackgroundObservation.enqueued;
  });

  /// Inserts the observed events in bounded batches and returns those that
  /// were not stored yet, in observation order.
  List<String> _insertEvents(Observation observation) {
    final ids = observation.eventIds.toList();
    final inserted = <String>{};
    for (var start = 0; start < ids.length; start += _batchSize) {
      final batch = ids.sublist(start, min(start + _batchSize, ids.length));
      final rows = _database.select(
        'INSERT OR IGNORE INTO observed_events (topic_id, event_id) VALUES '
        '${List.filled(batch.length, '(?, ?)').join(', ')} RETURNING event_id',
        [
          for (final id in batch) ...[observation.topicId, id],
        ],
      );
      inserted.addAll(rows.map((row) => row['event_id'] as String));
    }
    return [
      for (final id in ids)
        if (inserted.contains(id)) id,
    ];
  }

  int _allocatePlatformId() {
    final next =
        _database
                .select('SELECT next_id FROM platform_ids WHERE id = 1')
                .single['next_id']
            as int;
    if (next > maxPlatformId) {
      throw const _Refused(NotificationsPlatformIdsExhaustedFailure());
    }
    _database.execute('UPDATE platform_ids SET next_id = ? WHERE id = 1', [
      next + 1,
    ]);
    return next;
  }

  @override
  Future<Result<ClaimedNotification?, NotificationsFailure>> claimNext({
    DateTime? now,
  }) async => _transaction(() {
    final current = (now ?? DateTime.now()).toUtc().millisecondsSinceEpoch;
    final rows = _database.select(
      '''SELECT event_id, owner, platform_id, title, body, created_at
         FROM outbox
         WHERE state = 'pending'
            OR (state = 'delivering' AND claimed_until <= ?)
         ORDER BY created_at, event_id LIMIT 1''',
      [current],
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    final token = _claimToken();
    _database.execute(
      '''UPDATE outbox SET state = 'delivering', claim_token = ?,
         claimed_until = ? WHERE event_id = ?''',
      [token, current + claimLease.inMilliseconds, row['event_id']],
    );
    return ClaimedNotification(
      claimToken: token,
      platformId: row['platform_id'] as int,
      owner: NotificationOwnerMapper.decode(row['owner'] as String),
      notification: LocalNotification(
        eventId: row['event_id'] as String,
        title: row['title'] as String,
        body: row['body'] as String,
        createdAt: DateTime.fromMillisecondsSinceEpoch(
          row['created_at'] as int,
          isUtc: true,
        ),
      ),
    );
  });

  @override
  Future<Result<void, NotificationsFailure>> settle(
    ClaimedNotification claim,
  ) async => _byClaim(
    'DELETE FROM outbox WHERE event_id = ? AND claim_token = ?',
    claim,
  );

  @override
  Future<Result<void, NotificationsFailure>> release(
    ClaimedNotification claim,
  ) async =>
      _byClaim('''UPDATE outbox SET state = 'pending', claim_token = NULL,
       claimed_until = NULL WHERE event_id = ? AND claim_token = ?''', claim);

  @override
  Future<Result<int, NotificationsFailure>> discardPending() async =>
      _transaction(() {
        _database.execute("DELETE FROM outbox WHERE state <> 'cancel_owed'");
        return _database.updatedRows;
      });

  @override
  Future<Result<void, NotificationsFailure>> markCancelOwed(
    ClaimedNotification claim,
  ) => _byClaim('''UPDATE outbox SET state = 'cancel_owed', claim_token = NULL,
       claimed_until = NULL WHERE event_id = ? AND claim_token = ?''', claim);

  @override
  Future<Result<List<({String eventId, int platformId})>, NotificationsFailure>>
  owedCancels() async => _transaction(
    () => [
      for (final row in _database.select(
        "SELECT event_id, platform_id FROM outbox WHERE state = 'cancel_owed' "
        'ORDER BY created_at, event_id',
      ))
        (
          eventId: row['event_id'] as String,
          platformId: row['platform_id'] as int,
        ),
    ],
  );

  @override
  Future<Result<void, NotificationsFailure>> clearCancelOwed([
    String? eventId,
  ]) async => _transaction(() {
    if (eventId == null) {
      _database.execute("DELETE FROM outbox WHERE state = 'cancel_owed'");
    } else {
      _database.execute(
        "DELETE FROM outbox WHERE state = 'cancel_owed' AND event_id = ?",
        [eventId],
      );
    }
  });

  /// A claim taken over after its lease expired no longer matches its token.
  Future<Result<void, NotificationsFailure>> _byClaim(
    String sql,
    ClaimedNotification claim,
  ) async {
    final updated = await _transaction(() {
      _database.execute(sql, [claim.notification.eventId, claim.claimToken]);
      return _database.updatedRows;
    });
    return switch (updated) {
      Err(:final failure) => Err(failure),
      Ok(value: 1) => const Ok(null),
      Ok() => const Err(NotificationsClaimLostFailure()),
    };
  }

  @override
  Future<Result<T, NotificationsFailure>> exclusive<T>(
    Future<T> Function() body, {
    Duration wait = busyWait,
  }) async {
    // Reentrant: the section's own writes run as savepoints inside it.
    if (_inSection) return Ok(await body());
    // One deadline for the queue of this isolate and for other isolates.
    final deadline = DateTime.now().add(wait);
    try {
      return await _exclusiveTurn(body, deadline);
    } on _Refused catch (refused) {
      return Err(refused.failure);
    }
  }

  Future<Result<T, NotificationsFailure>> _exclusiveTurn<T>(
    Future<T> Function() body,
    DateTime deadline,
  ) {
    return _inTurn(deadline: deadline, () async {
      if (!await _begin(deadline.difference(DateTime.now()))) {
        return const Err(NotificationsStorageFailure());
      }
      try {
        final value = await runZoned(body, zoneValues: {_section: true});
        _database.execute('COMMIT');
        return Ok(value);
      } on SqliteException {
        _rollback(_database);
        return const Err(NotificationsStorageFailure());
      } catch (_) {
        _rollback(_database);
        rethrow;
      }
    });
  }

  bool get _inSection => Zone.current[_section] == true;

  /// Runs [body] after every earlier turn of this isolate on this store file.
  /// With a [deadline], gives up waiting then (a storage failure, as for
  /// another isolate's section); later turns still wait for the earlier one.
  Future<R> _inTurn<R>(Future<R> Function() body, {DateTime? deadline}) async {
    final previous = _queues[_file];
    final turn = Completer<void>();
    _queues[_file] = turn.future;
    void release() {
      turn.complete();
      if (identical(_queues[_file], turn.future)) _queues.remove(_file);
    }

    if (previous != null) {
      final remaining = deadline?.difference(DateTime.now());
      final entered = remaining == null
          ? await previous.then((_) => true)
          : await previous
                .then((_) => true)
                .timeout(
                  remaining.isNegative ? Duration.zero : remaining,
                  onTimeout: () => false,
                );
      if (!entered) {
        // Keep the order: whoever queued after this turn waits for previous.
        unawaited(previous.whenComplete(release));
        throw const _Refused(NotificationsStorageFailure());
      }
    }
    try {
      return await body();
    } finally {
      release();
    }
  }

  Future<Result<T, NotificationsFailure>> _transaction<T>(
    T Function() body,
  ) async {
    if (_inSection) return _savepoint(body);
    return _inTurn(() => _immediate(body));
  }

  /// Takes the write lock, waiting while another isolate holds it. The wait
  /// yields to the event loop: SQLite's own busy handler is not relied on,
  /// and would block this isolate.
  Future<bool> _begin([Duration wait = busyWait]) async {
    final deadline = DateTime.now().add(wait.isNegative ? Duration.zero : wait);
    while (true) {
      try {
        _database.execute('BEGIN IMMEDIATE');
        return true;
      } on SqliteException catch (error) {
        if (error.resultCode != _busy || DateTime.now().isAfter(deadline)) {
          return false;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  static const _busy = 5;

  Result<T, NotificationsFailure> _savepoint<T>(T Function() body) {
    try {
      _database.execute('SAVEPOINT store_write');
    } on SqliteException {
      return const Err(NotificationsStorageFailure());
    }
    try {
      final value = body();
      _database.execute('RELEASE store_write');
      return Ok(value);
    } on SqliteException {
      _rollbackTo();
      return const Err(NotificationsStorageFailure());
    } on _Refused catch (refused) {
      _rollbackTo();
      return Err(refused.failure);
    } catch (_) {
      _rollbackTo();
      rethrow;
    }
  }

  void _rollbackTo() {
    try {
      _database.execute('ROLLBACK TO store_write');
      _database.execute('RELEASE store_write');
    } on SqliteException {
      // Nothing is open.
    }
  }

  Future<Result<T, NotificationsFailure>> _immediate<T>(
    T Function() body,
  ) async {
    if (!await _begin()) return const Err(NotificationsStorageFailure());
    try {
      final value = body();
      _database.execute('COMMIT');
      return Ok(value);
    } on SqliteException {
      _rollback(_database);
      return const Err(NotificationsStorageFailure());
    } on _Refused catch (refused) {
      _rollback(_database);
      return Err(refused.failure);
    } catch (_) {
      // A programming error, for instance in the aggregate callback.
      _rollback(_database);
      rethrow;
    }
  }

  static void _rollback(Database database) {
    try {
      database.execute('ROLLBACK');
    } on SqliteException {
      // Nothing is open.
    }
  }

  static int _nowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

  static String _claimToken() {
    final random = Random.secure();
    return base64UrlEncode(List.generate(24, (_) => random.nextInt(256)));
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _database.close();
  }
}

final class _Refused implements Exception {
  final NotificationsFailure failure;
  const _Refused(this.failure);
}
