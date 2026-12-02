import 'dart:math' as math;

import 'package:meta/meta.dart';
import 'package:drift/drift.dart';
import 'package:primitives/primitives.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import '../crypto/access_verifier.dart';
import '../domain/access_attempt.dart';
import '../domain/boot_clock.dart';
import '../domain/domain.dart';
import 'backup_guard.dart';
import 'boundary.dart';
import 'encrypted_database.dart' show databaseFileProblemOf;
import 'secrets_database.dart';
import 'system_boot_clock.dart';
import 'secrets_database.drift.dart';

/// Access authority over every view. Comparison and rate limiting commit together.
final class AccessRepository {
  static const _maxEpoch = 8640000000000000;
  static const _attemptIncrementMs = 60000;
  static const _maxCooldownMs = 3600000;

  /// Why [pin] may not be set or changed now, or null when it may: from
  /// [PinLength.newMinimum] to [PinLength.maximum] ASCII digits. Unlocking
  /// compares any entry, so an older shorter PIN still opens.
  static SecretFailure? refuseNewPin(String pin) {
    if (!_digits.hasMatch(pin) || pin.length < PinLength.newMinimum) {
      return const PinTooShortFailure();
    }
    if (pin.length > PinLength.maximum) return const PinTooLongFailure();
    return null;
  }

  static final _digits = RegExp(r'^[0-9]*$');

  final SecretsDatabase _database;
  final BackupGuard _guard;
  final BootClock _clock;
  final Stopwatch _cooldown = Stopwatch();
  ({int? until})? _cooldownState;

  @internal
  AccessRepository(
    this._database,
    this._guard, [
    this._clock = const SystemBootClock(),
  ]);

  static const _hourMs = 3600000;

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

  /// The attempt count and cooldown, after forgetting the failures the boot
  /// clock has earned back. A read: the decay is computed for display and
  /// persisted only by an unlock or a proposal, under the write lock, so a
  /// concurrent writer never holds the unlock screen up.
  Future<Result<AccessAttempt, SecretFailure>> status() => boundary(
    () async => _attempt(_decayed(await _state()), accepted: false),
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
  /// One guess counts as one attempt however many credentials exist: every
  /// distinct credential is evaluated, and the counter moves once if none
  /// matches. The views opened are those protected by a credential that
  /// matched, plus views with no credential. Presenting a view that needs no
  /// credential is not a success: a protected installation opens nothing unless
  /// a credential matches. A match never resets the counter, whoever enters
  /// it and however many credentials exist: failures are forgotten only with
  /// time ([_decayed]), so the counter tells nothing about other PINs.
  Future<
    Result<({AccessAttempt attempt, List<ViewSummary> opened}), SecretFailure>
  >
  authenticate(String candidate) => boundary(
    () => _database.transaction(() async {
      // Take the write lock before reading. Two SQLite connections must never
      // evaluate a guess against the same attempt count.
      final stored = await _stateForUpdate();
      final state = _boundedLock(stored);
      if (!identical(state, stored)) {
        await _database.update(_database.accessState).replace(state);
      }
      final blocked = _attempt(state, accepted: false);
      if (blocked.remaining > Duration.zero) {
        return (attempt: blocked, opened: const <ViewSummary>[]);
      }
      final views = await _views();
      final credentialIds = {for (final view in views) ?view.credentialId};
      if (credentialIds.isEmpty) {
        return (
          attempt: _attempt(state, accepted: true),
          opened: _summaries(views),
        );
      }
      final matched = <String>{};
      for (final id in credentialIds) {
        final credential = await _credentialRow(id);
        final output = await AccessVerifier.derive(candidate, credential.salt);
        if (AccessVerifier.equals(output, credential.verifier)) matched.add(id);
        output.fillRange(0, output.length, 0);
      }
      final accepted = matched.isNotEmpty;
      final next = accepted ? state : _charged(state);
      if (!identical(next, state)) {
        await _database.update(_database.accessState).replace(next);
      }
      return (
        attempt: _attempt(next, accepted: accepted),
        opened: accepted
            ? _summaries([
                for (final view in views)
                  if (view.credentialId == null ||
                      matched.contains(view.credentialId))
                    view,
              ])
            : const <ViewSummary>[],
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

  /// The secrets a PIN set now would have to prove: those of every view for a
  /// first PIN, which protects them all, otherwise those of [view]. Read only:
  /// a decision to protect is taken again under the write lock.
  Future<Result<List<Fingerprint>, SecretFailure>> unbackedSecrets(
    String view,
  ) async {
    final secrets = await boundary(() async {
      // A first PIN protects every view, so it owes a proof for all of them.
      if (!await _anyCredential()) return everyViewSecrets(_database);
      return viewSecrets(_database, view);
    }, orElse: FetchSecretFailure.new);
    return switch (secrets) {
      Ok(:final value) => _guard.missing(value),
      Err(:final failure) => Err(failure),
    };
  }

  /// Protects the view or replaces its PIN; with no PIN anywhere, protects
  /// every view. Either every write commits or none does, so a refusal keeps
  /// the old verifier and protection. Once a PIN exists, a new one is a
  /// proposal: it spends one attempt of the shared budget (see [_propose]).
  ///
  /// [opened] names the views the session opened: a change of PIN moves only
  /// those among the views that share the active view's credential.
  Future<Result<void, SecretFailure>> replaceCredential(
    String? next,
    String view, {
    Set<String> opened = const {},
  }) async {
    if (next != null) {
      if (refuseNewPin(next) case final refusal?) return Err(refusal);
    }
    SecretFailure? refused;
    final result = await boundary(
      () => inventoryWriteTransaction(_database, () async {
        refused = next == null
            ? await _remove(view)
            : await _set(next, view, opened);
      }),
      orElse: StoreSecretFailure.new,
    );
    final refusal = refused;
    return refusal == null ? result : Err(refusal);
  }

  Future<SecretFailure?> _set(
    String pin,
    String viewId,
    Set<String> opened,
  ) async {
    final state = await _stateForUpdate();
    final view = await _view(viewId);
    final views = await _views();
    if (views.every((row) => row.credentialId == null)) {
      return _protectEveryView(pin, state, views);
    }
    // A cooldown refuses before anything else is judged, as for a new view.
    if (await _cooling(state) case final cooling?) return cooling;
    final current = view.credentialId;
    final targets = [
      for (final row in views)
        if (row.id == view.id ||
            (current != null &&
                row.credentialId == current &&
                opened.contains(row.id)))
          row,
    ];
    // D66 gates protection, not a change of PIN: a view that already has a
    // verifier (a migrated one never proved its seeds) changes it without
    // adding a secret. Only no PIN -> PIN is judged.
    final unprotected = [
      for (final row in targets)
        if (row.credentialId == null) row.id,
    ];
    if (unprotected.isNotEmpty) {
      final secrets = <Fingerprint>{
        for (final id in unprotected) ...await viewSecrets(_database, id),
      };
      final refusal = await _guard.require(secrets);
      if (refusal != null) return refusal;
    }
    return _propose(pin, await _state(), {for (final row in targets) row.id});
  }

  /// A PIN proposed while a PIN exists: setting or changing one. Under the
  /// same write lock as an unlock, it waits for the same cooldown, spends one
  /// attempt whatever its outcome, and is compared with every credential, so
  /// proposing PINs is never a cheaper way to guess one than unlocking.
  ///
  /// A proposal that matches an existing credential moves [views] to it
  /// instead of writing a second row with the same PIN; otherwise [views] get
  /// a new row. Either way it opens nothing: the views of the matched
  /// credential open only at the next unlock with that PIN. A credential no
  /// view uses any more is deleted.
  Future<SecretFailure?> _propose(
    String pin,
    AccessStateRow stored,
    Set<String> views,
  ) async {
    final state = _boundedLock(stored);
    final blocked = _attempt(state, accepted: false);
    if (blocked.remaining > Duration.zero) {
      if (!identical(state, stored)) {
        await _database.update(_database.accessState).replace(state);
      }
      return PinCooldownFailure(blocked.remaining);
    }
    final charged = _charged(state);
    await _database.update(_database.accessState).replace(charged);
    final credentialIds = {for (final row in await _views()) ?row.credentialId};
    // The verifier a new row would get is derived before any comparison, on
    // both paths, so a match costs the same work as a miss.
    final salt = AccessVerifier.newSalt();
    final verifier = await AccessVerifier.derive(pin, salt);
    String? matched;
    for (final id in credentialIds) {
      final credential = await _credentialRow(id);
      final output = await AccessVerifier.derive(pin, credential.salt);
      // Every credential is derived, matched or not.
      if (AccessVerifier.equals(output, credential.verifier)) matched ??= id;
      output.fillRange(0, output.length, 0);
    }
    final String target;
    if (matched != null) {
      target = matched;
      verifier.fillRange(0, verifier.length, 0);
    } else {
      target = await _insertVerifier(salt, verifier);
    }
    await (_database.update(_database.views)..where((v) => v.id.isIn(views)))
        .write(ViewsCompanion(credentialId: Value(target)));
    for (final id in credentialIds) {
      await _deleteCredentialIfUnused(id);
    }
    await _recordMirage(charged);
    return null;
  }

  /// Whether a PIN may be proposed for a new view now, inside the caller's
  /// write transaction: refused before the first PIN, and during a cooldown.
  /// Checked before the view is written, so a refusal writes nothing.
  @internal
  Future<SecretFailure?> admitProposal() async {
    if (!await _anyCredential()) return const FirstPinRequiredFailure();
    return _cooling(await _decayedState());
  }

  /// The cooldown refusal of [stored], or null when a guess may be taken. A
  /// deadline left by a clock that ran ahead is bounded and persisted, under
  /// the caller's write lock, whatever the outcome.
  Future<PinCooldownFailure?> _cooling(AccessStateRow stored) async {
    final state = _boundedLock(stored);
    if (!identical(state, stored)) {
      await _database.update(_database.accessState).replace(state);
    }
    final blocked = _attempt(state, accepted: false);
    if (blocked.remaining > Duration.zero) {
      return PinCooldownFailure(blocked.remaining);
    }
    return null;
  }

  /// Gives the new view [viewId] the PIN [pin] as a proposal, inside the
  /// caller's write transaction, after [admitProposal] admitted it.
  @internal
  Future<void> proposeForNewView(String pin, String viewId) async {
    final refusal = await _propose(pin, await _state(), {viewId});
    if (refusal != null) throw const _InvalidAccessState();
  }

  /// Gives the new view [viewId] the credential of [source], inside the
  /// caller's write transaction. Returns whether it is protected.
  @internal
  Future<bool> inheritProtection(String viewId, String source) async {
    final credential = (await _view(source)).credentialId;
    if (credential == null) return false;
    await (_database.update(_database.views)..where((v) => v.id.equals(viewId)))
        .write(ViewsCompanion(credentialId: Value(credential)));
    await _recordMirage(await _state());
    return true;
  }

  /// Whether [view] has a PIN, for a decision taken under the write lock.
  @internal
  Future<bool> isViewProtected(String view) async =>
      (await _view(view)).credentialId != null;

  /// [state] after one more failed attempt, with the deadline it earns.
  AccessStateRow _charged(AccessStateRow state) {
    final attempts = state.failedAttempts.clamp(0, _maxEpoch) + 1;
    final cooldown = _cooldownMilliseconds(attempts);
    final until = cooldown == 0
        ? null
        : (DateTime.now().millisecondsSinceEpoch + cooldown).clamp(
            -_maxEpoch,
            _maxEpoch,
          );
    return state.copyWith(
      failedAttempts: attempts,
      lockedUntil: Value(until),
      // The first failure starts the hour after which one is forgotten.
      decayBootMs: Value(state.decayBootMs ?? _clock.now()?.inMilliseconds),
    );
  }

  Future<String> _insertCredential(String pin) async {
    final salt = AccessVerifier.newSalt();
    return _insertVerifier(salt, await AccessVerifier.derive(pin, salt));
  }

  Future<String> _insertVerifier(Uint8List salt, Uint8List verifier) async {
    final id = _newCredentialId();
    await _database
        .into(_database.credentials)
        .insert(
          CredentialsCompanion.insert(
            id: id,
            scheme: AccessVerifier.scheme,
            salt: salt,
            params: AccessVerifier.params,
            verifier: verifier,
          ),
        );
    return id;
  }

  /// Turns Mirage on, in the caller's transaction, once two views or more
  /// are protected. Nothing turns it off.
  Future<void> _recordMirage(AccessStateRow state) async {
    if (state.mirageActive) return;
    final protected = await (_database.select(
      _database.views,
    )..where((v) => v.credentialId.isNotNull())).get();
    if (protected.length < 2) return;
    await _database
        .update(_database.accessState)
        .replace(state.copyWith(mirageActive: true));
  }

  /// Removes the PIN of [viewId]. Refused for every view once Mirage is on,
  /// so protection stays on every view; a PIN can still be changed.
  Future<SecretFailure?> _remove(String viewId) async {
    final state = await _stateForUpdate();
    if (state.mirageActive) return const PinRemovalRefusedFailure();
    final view = await _view(viewId);
    final existing = await _credentialOf(view);
    await (_database.update(_database.views)
          ..where((v) => v.id.equals(view.id)))
        .write(const ViewsCompanion(credentialId: Value(null)));
    if (existing != null) await _deleteCredentialIfUnused(existing.id);
    // The counter belongs to the credentials. Another protected view's guesses
    // are not this session's to forget.
    final others = await _protectedViewsOtherThan(view.id);
    if (others == 0) {
      final reset = state.copyWith(
        failedAttempts: 0,
        lockedUntil: const Value(null),
        decayBootMs: const Value(null),
      );
      await _database.update(_database.accessState).replace(reset);
      _remaining(reset);
    }
    return null;
  }

  /// The first PIN of the installation protects every view in this one
  /// transaction, or none: a refusal writes nothing. Its proof covers the
  /// secrets of every view. When it protects two views or more, Mirage starts
  /// and stays on.
  Future<SecretFailure?> _protectEveryView(
    String pin,
    AccessStateRow state,
    List<AccessViewRow> views,
  ) async {
    final refusal = await _guard.require(await everyViewSecrets(_database));
    if (refusal != null) return refusal;
    final id = await _insertCredential(pin);
    await _database
        .update(_database.views)
        .write(ViewsCompanion(credentialId: Value(id)));
    // All or none: a view the write did not reach, whatever kept it, rolls
    // the whole protection back.
    final missed = await _database
        .customSelect(
          'SELECT COUNT(*) AS n FROM views '
          'WHERE credential_id IS NULL OR credential_id != ?',
          variables: [Variable(id)],
        )
        .getSingle();
    if (missed.read<int>('n') != 0) throw const _InvalidAccessState();
    final next = state.copyWith(
      failedAttempts: 0,
      lockedUntil: const Value(null),
      decayBootMs: const Value(null),
      mirageActive: state.mirageActive || views.length >= 2,
    );
    await _database.update(_database.accessState).replace(next);
    _remaining(next);
    return null;
  }

  static String _newCredentialId() {
    final random = math.Random.secure();
    return 'credential-${[for (var i = 0; i < 8; i++) random.nextInt(256).toRadixString(16).padLeft(2, '0')].join()}';
  }

  Future<void> _deleteCredentialIfUnused(String id) async {
    final remaining = await (_database.select(
      _database.views,
    )..where((v) => v.credentialId.equals(id))).get();
    if (remaining.isEmpty) {
      await (_database.delete(
        _database.credentials,
      )..where((c) => c.id.equals(id))).go();
    }
  }

  Future<int> _protectedViewsOtherThan(String id) async =>
      (await (_database.select(_database.views)..where(
                (v) => v.id.equals(id).not() & v.credentialId.isNotNull(),
              ))
              .get())
          .length;

  Future<List<AccessViewRow>> _views() async {
    final views =
        await (_database.select(_database.views)..orderBy([
              (v) => OrderingTerm.asc(v.name),
              (v) => OrderingTerm.asc(v.id),
            ]))
            .get();
    if (views.isEmpty) throw const _InvalidAccessState();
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
    if (state == null) throw const _InvalidAccessState();
    return state;
  }

  /// The state under the write lock, with the failures the boot clock has
  /// earned back already forgotten and persisted.
  Future<AccessStateRow> _stateForUpdate() async {
    await serializeInventoryWrites(_database);
    return _decayedState();
  }

  /// [_state] after [_decayed], persisted when it changed. The caller holds
  /// the write lock.
  Future<AccessStateRow> _decayedState() async {
    final stored = await _state();
    final state = _decayed(stored);
    if (!identical(state, stored)) {
      await _database.update(_database.accessState).replace(state);
    }
    return state;
  }

  /// [state] with one failed attempt forgotten per full hour of boot-clock
  /// time since its anchor, the leftover part of an hour kept. After a reboot
  /// the clock restarts below the anchor, and only the time since boot
  /// counts, which never overstates the time that passed. The wall clock is
  /// never read, so changing it speeds nothing up; an unreadable clock
  /// forgets nothing.
  AccessStateRow _decayed(AccessStateRow state) {
    if (state.failedAttempts <= 0) {
      return state.decayBootMs == null
          ? state
          : state.copyWith(decayBootMs: const Value(null));
    }
    final now = _clock.now()?.inMilliseconds;
    if (now == null) return state;
    final anchor = state.decayBootMs;
    if (anchor == null) return state.copyWith(decayBootMs: Value(now));
    final elapsed = now >= anchor ? now - anchor : now;
    final hours = elapsed ~/ _hourMs;
    final rebased = now - elapsed % _hourMs;
    if (hours == 0) {
      return rebased == anchor
          ? state
          : state.copyWith(decayBootMs: Value(rebased));
    }
    final left = math.max(0, state.failedAttempts - hours);
    return state.copyWith(
      failedAttempts: left,
      decayBootMs: Value(left == 0 ? null : rebased),
    );
  }

  Future<AccessViewRow> _view(String id) async {
    final view = await (_database.select(
      _database.views,
    )..where((v) => v.id.equals(id))).getSingleOrNull();
    if (view == null) throw const _InvalidAccessState();
    return view;
  }

  Future<bool> _anyCredential() async {
    final views = await _database.select(_database.views).get();
    if (views.isEmpty) throw const _InvalidAccessState();
    for (final view in views) {
      if (await _credentialOf(view) != null) return true;
    }
    return false;
  }

  /// The credential protecting [view], or null when it has none. A reference
  /// to a missing or unsupported credential is an invalid state, never an
  /// unprotected view.
  Future<Credential?> _credentialOf(AccessViewRow view) async {
    final id = view.credentialId;
    return id == null ? null : _credentialRow(id);
  }

  Future<Credential> _credentialRow(String id) async {
    final credential = await (_database.select(
      _database.credentials,
    )..where((c) => c.id.equals(id))).getSingleOrNull();
    if (credential == null ||
        !AccessVerifier.supports(
          storedScheme: credential.scheme,
          storedParams: credential.params,
          salt: credential.salt,
          verifier: credential.verifier,
        )) {
      throw const _InvalidAccessState();
    }
    return credential;
  }

  AccessAttempt _attempt(AccessStateRow state, {required bool accepted}) {
    final epoch = state.lockedUntil;
    return AccessAttempt(
      accepted: accepted,
      failedAttempts: state.failedAttempts,
      lockedUntil: epoch == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(epoch),
      remaining: _remaining(state),
    );
  }

  Duration _remaining(AccessStateRow state) {
    // Keyed on the deadline alone: a failure always writes a new one, while
    // forgetting failures with time must not start the delay over.
    final snapshot = (until: state.lockedUntil);
    if (snapshot != _cooldownState) {
      _cooldownState = snapshot;
      _cooldown
        ..reset()
        ..start();
    }
    // A new process or a write from another connection has no trusted elapsed
    // time for this state. Apply its full delay from the first observation.
    final cooldown = _cooldownMilliseconds(state.failedAttempts);
    final monotonic = cooldown - _cooldown.elapsedMilliseconds;
    final now = DateTime.now().millisecondsSinceEpoch;
    // A deadline written while the clock ran ahead never outlasts the delay
    // its attempt count earns.
    final wall = math.min((snapshot.until ?? now) - now, cooldown);
    return Duration(
      milliseconds: math.max(wall, monotonic).clamp(0, _maxEpoch),
    );
  }

  /// [state] with a deadline no later than the cooldown its attempts earn from
  /// now. A deadline set while the device clock ran ahead would otherwise lock
  /// the PIN until that date once the clock is restored. Callers persist the
  /// result under the write lock, so the bounded deadline then elapses.
  AccessStateRow _boundedLock(AccessStateRow state) {
    final until = state.lockedUntil;
    if (until == null) return state;
    final now = DateTime.now().millisecondsSinceEpoch;
    final cooldown = _cooldownMilliseconds(state.failedAttempts);
    if (until - now <= cooldown) return state;
    return state.copyWith(
      lockedUntil: Value(
        cooldown == 0 ? null : (now + cooldown).clamp(-_maxEpoch, _maxEpoch),
      ),
    );
  }

  /// One minute more per failure after the third, at most one hour.
  static int _cooldownMilliseconds(int attempts) =>
      (attempts - 3).clamp(0, _maxCooldownMs ~/ _attemptIncrementMs) *
      _attemptIncrementMs;
}

/// The secrets of every view, for a first PIN that protects them all.
Future<List<Fingerprint>> everyViewSecrets(SecretsDatabase database) async {
  final all = <Fingerprint>{};
  for (final view in await database.select(database.views).get()) {
    all.addAll(await viewSecrets(database, view.id));
  }
  return List.unmodifiable(all);
}

final class _InvalidAccessState implements Exception {
  const _InvalidAccessState();
}
