import 'package:meta/meta.dart';
import 'package:drift/drift.dart';
import 'package:primitives/primitives.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import '../domain/access_attempt.dart';
import '../domain/domain.dart';
import 'backup_guard.dart';
import 'boundary.dart';
import 'credential_ledger.dart';
import 'encrypted_database.dart' show databaseFileProblemOf;
import 'secrets_database.dart';
import 'secrets_database.drift.dart';
import 'view_format.dart' show multiViewSupported;

/// One accepted or refused authentication: the views it opened and the
/// credentials that opened them.
typedef AccessOutcome = ({
  AccessAttempt attempt,
  List<ViewSummary> opened,
  Set<String> credentials,
});

/// Access authority over every view. Comparison and rate limiting commit
/// together, and every credential keeps its own counter.
final class AccessRepository {
  final SecretsDatabase _database;
  final BackupGuard _guard;
  final CredentialLedger _ledger;

  @internal
  AccessRepository(this._database, this._guard, this._ledger);

  /// Whether any view requires a credential.
  Future<Result<bool, SecretFailure>> isProtected() =>
      boundary(_anyCredential, orElse: FetchSecretFailure.new);

  /// The read that opens an admitted inventory. Unlike [isProtected] its
  /// failure keeps the engine's cause, so the caller can tell damaged data
  /// from contention or an access error.
  Future<Result<bool, DatabaseOpenFailure>> protectionAtOpen() async {
    try {
      return Ok(await _anyCredential());
    } on SqliteException catch (error) {
      return Err(DatabaseFileUnavailable(databaseFileProblemOf(error)));
    } on Exception {
      // Not proof that the data is damaged.
      return const Err(
        DatabaseFileUnavailable(DatabaseFileProblem.inaccessible),
      );
    }
  }

  Future<Result<AccessAttempt, SecretFailure>> status() => boundary(
    () async => _ledger.attempt(await _ledger.rows(), accepted: false),
    orElse: FetchSecretFailure.new,
  );

  /// The view opened last, or null. Callers use it only among opened views.
  /// A failed read is a failure: it is not hidden as "no memory".
  Future<Result<String?, SecretFailure>> lastView() => boundary(
    () async => (await _state()).lastViewId,
    orElse: FetchSecretFailure.new,
  );

  /// Remembers [id] for the next opening. The opening does not depend on it,
  /// so a failure is returned for the caller to log, never thrown.
  Future<Result<void, SecretFailure>> rememberView(String id) =>
      boundary(() async {
        await _database.customStatement(
          'UPDATE access_state SET last_view_id = ? WHERE singleton = 1',
          [id],
        );
      }, orElse: StoreSecretFailure.new);

  /// The views a session may open when no view requires a credential: all of
  /// them, with no attempt counted. A protected view makes this a refusal.
  Future<Result<List<ViewSummary>?, SecretFailure>> openWithoutCredential() =>
      boundary(() async {
        final views = await _views();
        if (views.any((view) => view.credentialId != null)) return null;
        return _summaries(views);
      }, orElse: FetchSecretFailure.new);

  /// The current summaries of [ids], for a session that already opened them.
  /// A view that no longer exists is left out; no other view is added.
  Future<Result<List<ViewSummary>, SecretFailure>> summariesOf(
    Iterable<ViewId> ids,
  ) => boundary(() async {
    final wanted = {for (final id in ids) id.value};
    return _summaries([
      for (final view in await _views())
        if (wanted.contains(view.id)) view,
    ]);
  }, orElse: FetchSecretFailure.new);

  /// One authentication against every credential at once.
  ///
  /// Every credential is derived. A credential in its own cooldown is not
  /// compared, and its counter and deadline stay as they are. When nothing
  /// matches, every compared credential counts one more failure; a match
  /// forgives the matching credentials only, so a known PIN never forgives
  /// the guesses spent on another. A matching credential that recorded skipped
  /// credentials owes each one compared now and not matching one failure, at
  /// most once per entry. Credentials sharing the PIN are merged.
  ///
  /// The views opened are those of the matching credentials. When any view has
  /// a credential, a view without one is never opened: protection is all or
  /// none, and a file that mixes them is refused.
  Future<Result<AccessOutcome, SecretFailure>> authenticate(String candidate) =>
      _refusing(
        () => _database.transaction(() async {
          // Take the write lock before reading. Two SQLite connections must
          // never evaluate a guess against the same attempt count.
          await serializeInventoryWrites(_database);
          final views = await _views();
          final rows = await _ledger.bounded(await _ledger.rows());
          if (rows.isEmpty) {
            return (
              attempt: _ledger.attempt(rows, accepted: true),
              opened: _summaries(views),
              credentials: const <String>{},
            );
          }
          await _ledger.checkAllOrNone();
          final byId = {for (final row in rows) row.id: row};
          final compared = {
            for (final row in rows)
              if (!_ledger.cooling(row)) row.id,
          };
          final matched = await _ledger.matches(candidate, rows, compared);
          if (matched.isEmpty) {
            for (final id in compared) {
              final charged = _ledger.charged(byId[id] ?? _missing());
              byId[id] = charged;
              await _ledger.write(charged);
            }
            return (
              attempt: _ledger.attempt([...byId.values], accepted: false),
              opened: const <ViewSummary>[],
              credentials: const <String>{},
            );
          }
          final listings = {
            for (final id in matched) id: await _ledger.skips(id),
          };
          final outcome = CredentialLedger.unlockOutcome(
            compared: compared,
            matched: matched,
            listings: listings,
          );
          for (final (id, listed) in outcome.unlisted) {
            await _ledger.unlist(id, listed);
          }
          for (final id in outcome.charged) {
            byId[id] = _ledger.charged(byId[id] ?? _missing());
          }
          for (final id in outcome.forgiven) {
            byId[id] = _ledger.forgiven(byId[id] ?? _missing());
          }
          for (final id in {...outcome.charged, ...outcome.forgiven}) {
            await _ledger.write(byId[id] ?? _missing());
          }
          final opened = _summaries([
            for (final view in views)
              if (matched.contains(view.credentialId)) view,
          ]);
          final ordered = [...matched]..sort();
          final survivor = ordered.first;
          for (final duplicate in ordered.skip(1)) {
            await _ledger.merge(from: duplicate, into: survivor);
            byId.remove(duplicate);
          }
          return (
            attempt: _ledger.attempt([...byId.values], accepted: true),
            opened: opened,
            credentials: {survivor},
          );
        }),
        orElse: FetchSecretFailure.new,
      );

  Future<Result<void, SecretFailure>> setBackgroundEnabled(
    bool enabled,
    String viewId,
  ) => boundary(
    () => guardedTransaction(_database, () async {
      final view = await _view(viewId);
      await (_database.update(_database.views)
            ..where((v) => v.id.equals(view.id)))
          .write(ViewsCompanion(backgroundEnabled: Value(enabled)));
    }),
    orElse: StoreSecretFailure.new,
  );

  /// The secrets a first PIN would have to prove, or those of the active view
  /// once a PIN exists. A first PIN protects every view, so it covers the
  /// secrets of every view. Read only: the decision is taken again under the
  /// write lock.
  Future<Result<List<Fingerprint>, SecretFailure>> unbackedSecrets(
    String view,
  ) async {
    final secrets = await boundary(() async {
      if (await _anyCredential()) return viewSecrets(_database, view);
      return everyViewSecrets(_database);
    }, orElse: FetchSecretFailure.new);
    return switch (secrets) {
      Ok(:final value) => _guard.missing(value),
      Err(:final failure) => Err(failure),
    };
  }

  /// Sets the first PIN on every view, or changes the PIN of the active
  /// view's credential for every view that shares it. Either every write
  /// commits or none does, so a refusal keeps the old verifier, counters and
  /// protection.
  ///
  /// A change of PIN is a proposal: when the new PIN is already another
  /// credential's, the views move to that credential. It moves exactly the
  /// views of [openedViews] on the active view's credential; a view the
  /// session did not open keeps the old PIN, so the outcome is the same
  /// whether the session wrote that credential or joined it.
  ///
  /// Returns the credentials the session may now count as opened.
  Future<Result<Set<String>, SecretFailure>> setCredential(
    String pin,
    String viewId, {
    required Set<String> opened,
    required Set<String> openedViews,
    required String? currentPin,
  }) => reauthenticated(
    _database,
    _ledger,
    viewId: viewId,
    currentPin: currentPin,
    command: () async {
      await _ledger.checkAllOrNone();
      final view = await _view(viewId);
      final current = view.credentialId;
      if (current == null) {
        // D66 gates protection, not a change of PIN. A first PIN protects
        // every view at once, so it needs a proof for the seeds of every view.
        final refusal = await _guard.require(await everyViewSecrets(_database));
        if (refusal != null) throw Refused(refusal);
        final written = await _ledger.settle(
          await _ledger.propose(pin, opened),
        );
        await _database
            .update(_database.views)
            .write(ViewsCompanion(credentialId: Value(written.id)));
        await _ledger.checkAllOrNone();
        return {written.id};
      }
      // The PIN moves for the views this session opened on that credential,
      // whether it wrote the credential or joined it; a view it did not open
      // keeps its PIN.
      final users = await (_database.select(
        _database.views,
      )..where((v) => v.credentialId.equals(current))).get();
      final mine = {
        for (final user in users)
          if (openedViews.contains(user.id)) user.id,
      }..add(view.id);
      final proposal = await _ledger.propose(pin, opened);
      if (users.every((user) => mine.contains(user.id))) {
        final written = await _ledger.settle(proposal, rewrite: current);
        if (written.id == current) {
          await _ledger.write(
            _ledger.forgiven(
              (await _ledger.rows()).firstWhere((row) => row.id == current),
            ),
          );
        } else {
          // The PIN is another credential's: what the old PIN owed goes with
          // it.
          await _ledger.clearSkips(current);
          await _ledger.merge(from: current, into: written.id);
        }
        return {if (written.granted) written.id};
      }
      final written = await _ledger.settle(proposal);
      await (_database.update(_database.views)..where((v) => v.id.isIn(mine)))
          .write(ViewsCompanion(credentialId: Value(written.id)));
      return {if (written.granted) written.id};
    },
  );

  /// Gives [viewId], already protected, a different PIN. The PIN is a
  /// proposal: when it is already another credential's, the view joins that
  /// credential. The credential it leaves is deleted once no view uses it.
  /// The view's background grant is turned off. Returns the credentials the
  /// session may now count as opened.
  Future<Result<Set<String>, SecretFailure>> setPin(
    String pin,
    String viewId, {
    required Set<String> opened,
    required String activeView,
    required String currentPin,
  }) async {
    // A build with one view changes its PIN through setCredential only.
    if (!multiViewSupported) return const Err(ViewsUnsupportedFailure());
    return reauthenticated(
      _database,
      _ledger,
      viewId: activeView,
      currentPin: currentPin,
      command: () async {
        await _ledger.checkAllOrNone();
        final view = await _view(viewId);
        final current = view.credentialId;
        if (current == null) {
          throw const Refused(ViewProtectionConflictFailure());
        }
        final written = await _ledger.settle(
          await _ledger.propose(pin, opened),
        );
        await (_database.update(
          _database.views,
        )..where((v) => v.id.equals(view.id))).write(
          ViewsCompanion(
            credentialId: Value(written.id),
            backgroundEnabled: const Value(false),
          ),
        );
        await _ledger.deleteIfUnused(current);
        return {if (written.granted) written.id};
      },
    );
  }

  /// Removes the PIN of the installation's single view. A build that
  /// supports several views refuses: protection stays all or none.
  Future<Result<void, SecretFailure>> removeCredential(
    String viewId, {
    required String? currentPin,
  }) async {
    if (multiViewSupported) return const Err(PinRemovalRefusedFailure());
    final removed = await reauthenticated<bool>(
      _database,
      _ledger,
      viewId: viewId,
      currentPin: currentPin,
      command: () async {
        final view = await _view(viewId);
        final current = view.credentialId;
        if (current != null) {
          await (_database.update(_database.views)
                ..where((v) => v.id.equals(view.id)))
              .write(const ViewsCompanion(credentialId: Value(null)));
          await _ledger.deleteIfUnused(current);
        }
        await _ledger.checkAllOrNone();
        return true;
      },
    );
    return removed.map((_) {});
  }

  Future<Result<T, SecretFailure>> _refusing<T>(
    Future<T> Function() body, {
    required SecretFailure Function(String) orElse,
  }) => refusing(body, orElse: orElse);

  Future<List<AccessViewRow>> _views() async {
    final views =
        await (_database.select(_database.views)..orderBy([
              (v) => OrderingTerm.asc(v.name),
              (v) => OrderingTerm.asc(v.id),
            ]))
            .get();
    if (views.isEmpty) throw const InvalidAccessState();
    return views;
  }

  List<ViewSummary> _summaries(List<AccessViewRow> views) => List.unmodifiable([
    for (final view in views)
      ViewSummary(
        id: ViewId(view.id),
        name: view.name,
        isProtected: view.credentialId != null,
        backgroundEnabled: view.backgroundEnabled,
      ),
  ]);

  Future<AccessStateRow> _state() async {
    final state = await _database
        .select(_database.accessState)
        .getSingleOrNull();
    if (state == null) throw const InvalidAccessState();
    return state;
  }

  Future<AccessViewRow> _view(String id) async {
    final view = await (_database.select(
      _database.views,
    )..where((v) => v.id.equals(id))).getSingleOrNull();
    if (view == null) throw const InvalidAccessState();
    return view;
  }

  /// Whether any view references a credential. A reference to a missing or
  /// unsupported credential is an invalid state, never an unprotected view.
  Future<bool> _anyCredential() async {
    final views = await _database.select(_database.views).get();
    if (views.isEmpty) throw const InvalidAccessState();
    final referenced = {for (final view in views) ?view.credentialId};
    if (referenced.isEmpty) return false;
    final rows = await _ledger.rows();
    if (rows.length != referenced.length) throw const InvalidAccessState();
    return true;
  }

  static Never _missing() => throw const InvalidAccessState();
}

/// The secrets of every view, for a first PIN that protects them all.
Future<List<Fingerprint>> everyViewSecrets(SecretsDatabase database) async {
  final all = <Fingerprint>{};
  for (final view in await database.select(database.views).get()) {
    all.addAll(await viewSecrets(database, view.id));
  }
  return List.unmodifiable(all);
}

/// Runs [command] in one write transaction after the current PIN of
/// [viewId]'s credential is verified like an unlock entry: counted, refused
/// during a cooldown, a miss charged. A refusal commits its charge and returns
/// [AccessRefusedFailure] without running [command]. A view without a
/// credential needs no current PIN. [verify] false runs [command] alone.
Future<Result<T, SecretFailure>> reauthenticated<T extends Object>(
  SecretsDatabase database,
  CredentialLedger ledger, {
  required String viewId,
  required String? currentPin,
  required Future<T> Function() command,
  bool verify = true,
  bool Function(T)? catalogueChanged,
}) async {
  ({Duration? remaining})? denied;
  final result = await refusing<T?>(
    () => inventoryWriteTransaction<T?>(
      database,
      () async {
        await serializeInventoryWrites(database);
        final view = await (database.select(
          database.views,
        )..where((v) => v.id.equals(viewId))).getSingleOrNull();
        if (view == null) throw const InvalidAccessState();
        final credential = view.credentialId;
        if (verify && credential != null) {
          denied = await ledger.verifyCurrent(currentPin, credential);
          if (denied != null) return null;
        }
        return command();
      },
      catalogueChanged: (value) =>
          value != null && (catalogueChanged?.call(value) ?? false),
    ),
    orElse: StoreSecretFailure.new,
  );
  if (denied case (:final remaining)) {
    return Err(AccessRefusedFailure(remaining));
  }
  return switch (result) {
    Ok(:final T value) => Ok(value),
    Ok() => const Err(StoreSecretFailure('no outcome')),
    Err(:final failure) => Err(failure),
  };
}

/// A typed refusal decided inside a transaction: thrown so the transaction
/// rolls back, and returned as its failure by [refusing].
final class Refused implements Exception {
  final SecretFailure failure;

  @internal
  const Refused(this.failure);
}

/// Runs [body] through [boundary] and turns the refusals it throws into their
/// failures, after the transaction rolled back.
Future<Result<T, SecretFailure>> refusing<T>(
  Future<T> Function() body, {
  required SecretFailure Function(String) orElse,
}) async {
  SecretFailure? refused;
  final result = await boundary<T?>(() async {
    try {
      return await body();
    } on Refused catch (refusal) {
      refused = refusal.failure;
    } on MixedProtection {
      refused = const MixedViewProtectionFailure();
    }
    return null;
  }, orElse: orElse);
  if (refused case final refusal?) return Err(refusal);
  return switch (result) {
    Ok(:final T value) => Ok(value),
    Ok() => Err(orElse('no outcome')),
    Err(:final failure) => Err(failure),
  };
}
