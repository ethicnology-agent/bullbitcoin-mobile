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

  /// The last remainder this process computed for a wait, and when: the
  /// stopwatch fallback resumes from it rather than from the full wait.
  ({Object wait, int remaining, int at})? _lastSeen;

  @internal
  AccessRepository(
    this._database,
    this._guard, [
    this._clock = const SystemBootClock(),
  ]);

  static const _hourMs = 3600000;

  /// The most distinct PINs an installation holds, and the derivations every
  /// unlock and proposal costs, whatever the number stored.
  static const maxCredentials = 3;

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
  /// clock has earned back. Strictly a read: the decay and a served wait are
  /// computed for display and recorded only when the inventory opens or by an
  /// unlock or a proposal, under the write lock, so a concurrent writer never
  /// holds the unlock screen up.
  Future<Result<AccessAttempt, SecretFailure>> status() => boundary(
    () async => _attempt(_decayed(_captured(await _state())), accepted: false),
    orElse: FetchSecretFailure.new,
  );

  /// Records the state as the write paths keep it, when the foreground opens
  /// the inventory: a wait that elapsed while the app was closed is cleared
  /// then, so a later reboot cannot bring it back.
  ///
  /// Best effort and recoverable: a failure is returned for the caller to log
  /// as a warning, never reported, and the next write settles again.
  Future<Result<void, SecretFailure>> settleAtOpen() => boundary(
    () => inventoryWriteTransaction(_database, () async {
      await _stateForUpdate();
    }),
    orElse: StoreSecretFailure.new,
    reportFailure: false,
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
      final state = await _stateForUpdate();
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
      final rows = [for (final id in credentialIds) await _credentialRow(id)];
      final derived = await _deriveAgainst(candidate, rows);
      final matched = <String>{
        for (final (index, row) in rows.indexed)
          if (AccessVerifier.equals(derived.outputs[index], row.verifier))
            row.id,
      };
      for (final output in derived.outputs) {
        output.fillRange(0, output.length, 0);
      }
      final accepted = matched.isNotEmpty;
      // A match owes nothing more: no wait remained to be served.
      final next = accepted ? _withoutWait(state) : _charged(state);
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
    String view, {
    bool? everyView,
  }) async {
    final secrets = await boundary<List<Fingerprint>?>(() async {
      // A first PIN protects every view, so it owes a proof for all of them.
      final unprotected = !await _anyCredential();
      if (everyView == true && !unprotected) {
        return null;
      }
      if (unprotected && everyView != false) return everyViewSecrets(_database);
      return viewSecrets(_database, view);
    }, orElse: FetchSecretFailure.new);
    return switch (secrets) {
      Ok(value: null) => const Err(PinRejectedFailure()),
      Ok(value: final value?) => _guard.missing(value),
      Err(:final failure) => Err(failure),
    };
  }

  Future<Result<List<Fingerprint>, SecretFailure>> backupSeedMembers(
    String view,
  ) => boundary(
    () => viewSecrets(_database, view),
    orElse: FetchSecretFailure.new,
  );

  /// Protects the view or replaces its PIN; with no PIN anywhere, protects
  /// every view. Either every write commits or none does, so a refusal keeps
  /// the old verifier and protection. Once a PIN exists, a new one is a
  /// proposal: it spends one attempt of the shared budget (see [_propose]).
  /// There is no removal: once a PIN exists it can only be changed.
  ///
  /// [opened] names the views the session opened: a change of PIN moves only
  /// those among the views that share the active view's credential.
  Future<Result<void, SecretFailure>> replaceCredential(
    String next,
    String view, {
    Set<String> opened = const {},
  }) async {
    if (refuseNewPin(next) case final refusal?) return Err(refusal);
    SecretFailure? refused;
    final result = await boundary(
      () => inventoryWriteTransaction(_database, () async {
        refused = await _set(next, view, opened);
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
      return _protectEveryView(pin, state);
    }
    // A cooldown refuses before anything else is judged, as for a new view.
    if (_cooling(state) case final cooling?) return cooling;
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
    final moving = {for (final row in targets) row.id};
    final decided = await _decide(
      pin,
      await _state(),
      releasing: {
        for (final row in views)
          if (row.credentialId case final id?)
            if (views.every(
              (other) => other.credentialId != id || moving.contains(other.id),
            ))
              id,
      },
    );
    return switch (decided) {
      ProposalRefused(:final failure) => failure,
      final ProposalAdmitted admitted => await _assign(admitted, moving),
    };
  }

  /// A PIN proposed while a PIN exists: setting or changing one, or giving a
  /// new view a PIN of its own. Under the same write lock as an unlock, it
  /// waits for the same cooldown, spends one attempt whatever its outcome, and
  /// costs the same [maxCredentials] derivations as an unlock, so proposing
  /// PINs is never a cheaper way to guess one than unlocking, and its duration
  /// does not tell how many PINs exist.
  ///
  /// A weak PIN ([PinStrength]) is always refused with [PinRejectedFailure],
  /// even when it matches a stored credential, so a weak PIN stored by an
  /// earlier release is never confirmed by a successful join. Otherwise a
  /// proposal that matches an existing credential joins it instead of writing
  /// a second row with the same PIN, and any other gets a new row, the
  /// verifier derived in a slot an unlock would spend on a placeholder; with
  /// no slot left at [maxCredentials] rows it is refused with the same
  /// [PinRejectedFailure]. Both refusals come only here, after the charge and
  /// the derivations, so they cannot be told apart. Either way it opens
  /// nothing: the views of a matched credential open only at the next unlock
  /// with that PIN.
  ///
  /// [releasing] names the credentials the proposal leaves without a view.
  /// At the limit, a new PIN rewrites the first of them in place, with the
  /// verifier already derived against its salt, so no extra derivation shows.
  Future<ProposalDecision> _decide(
    String pin,
    AccessStateRow state, {
    Set<String> releasing = const {},
  }) async {
    if (_cooling(state) case final cooling?) return ProposalRefused(cooling);
    final charged = _charged(state);
    await _database.update(_database.accessState).replace(charged);
    final rows = await _credentialRows();
    final derived = await _deriveAgainst(pin, rows);
    // The output a new or rewritten row takes is handed over, not copied;
    // every other one is zeroed here.
    Uint8List? handedOver;
    try {
      // Refused like the limit, never earlier, and even when it matches a
      // stored credential: joining one would confirm that PIN exists.
      if (PinStrength.isWeak(pin)) {
        return const ProposalRefused(PinRejectedFailure());
      }
      for (final (index, row) in rows.indexed) {
        if (AccessVerifier.equals(derived.outputs[index], row.verifier)) {
          return ProposalAdmitted._(matched: row.id);
        }
      }
      // A slot an unlock spends on a placeholder: a new row.
      if (derived.placeholders.isNotEmpty) {
        handedOver = derived.outputs[rows.length];
        return ProposalAdmitted._(
          salt: derived.placeholders.first,
          verifier: handedOver,
        );
      }
      // At the limit: rewrite a credential this proposal leaves unused.
      for (final (index, row) in rows.indexed) {
        if (releasing.contains(row.id)) {
          handedOver = derived.outputs[index];
          return ProposalAdmitted._(rewrite: row.id, verifier: handedOver);
        }
      }
      return const ProposalRefused(PinRejectedFailure());
    } finally {
      for (final output in derived.outputs) {
        if (identical(output, handedOver)) continue;
        output.fillRange(0, output.length, 0);
      }
    }
  }

  /// Gives [views] the credential [admitted] decided, writing its new row if
  /// it has one, and deletes the rows no view uses any more.
  Future<SecretFailure?> _assign(
    ProposalAdmitted admitted,
    Set<String> views,
  ) async {
    final matched = admitted.matched;
    final rewrite = admitted.rewrite;
    final salt = admitted.salt;
    final verifier = admitted.verifier;
    final String target;
    try {
      if (matched != null) {
        target = matched;
      } else if (rewrite != null && verifier != null) {
        await (_database.update(_database.credentials)
              ..where((row) => row.id.equals(rewrite)))
            .write(CredentialsCompanion(verifier: Value(verifier)));
        target = rewrite;
      } else if (salt != null && verifier != null) {
        target = await _insertVerifier(salt, verifier);
      } else {
        throw const _InvalidAccessState();
      }
    } finally {
      // Wiped whether the write committed or failed.
      admitted.discard();
    }
    final before = {for (final row in await _views()) ?row.credentialId};
    await (_database.update(_database.views)..where((v) => v.id.isIn(views)))
        .write(ViewsCompanion(credentialId: Value(target)));
    for (final id in before) {
      await _deleteCredentialIfUnused(id);
    }
    await _recordMirage(await _state());
    return null;
  }

  /// Derives [candidate] against [rows] and placeholders up to
  /// [maxCredentials], all at once, each in its own isolate, so the work and
  /// its duration do not depend on how many credentials exist. Placeholders
  /// use fresh random salts and never decide a match. The caller zeroes
  /// [outputs]: one per row, then one per placeholder.
  Future<({List<Uint8List> outputs, List<Uint8List> placeholders})>
  _deriveAgainst(String candidate, List<Credential> rows) async {
    final placeholders = [
      for (var i = rows.length; i < maxCredentials; i++)
        AccessVerifier.newSalt(),
    ];
    final outputs = await AccessVerifier.deriveAll(candidate, [
      for (final row in rows) row.salt,
      ...placeholders,
    ]);
    return (outputs: outputs, placeholders: placeholders);
  }

  /// Every stored credential, each checked as [_credentialRow] does.
  Future<List<Credential>> _credentialRows() async {
    final ids = {for (final row in await _views()) ?row.credentialId};
    return [for (final id in ids) await _credentialRow(id)];
  }

  /// Whether a PIN may be proposed for a new view now, inside the caller's
  /// write transaction, before anything is judged or written: refused before
  /// the first PIN and during a cooldown. Spends nothing.
  @internal
  Future<SecretFailure?> admitProposal() async {
    if (!await _anyCredential()) return const FirstPinRequiredFailure();
    return _cooling(await _decayedState());
  }

  /// Spends the attempt of a new view's PIN and decides its credential, once
  /// [admitProposal] admitted it and the backup is proved, before the view is
  /// written. A [PinRejectedFailure] keeps the attempt spent.
  @internal
  Future<ProposalDecision> decideForNewView(String pin) async =>
      _decide(pin, await _decayedState());

  /// Gives the new view [viewId] the credential [decideForNewView] decided,
  /// inside the same write transaction.
  @internal
  Future<void> proposeForNewView(ProposalAdmitted admitted, String viewId) =>
      _assign(admitted, {viewId});

  /// The cooldown refusal of [state], or null when a guess may be taken.
  PinCooldownFailure? _cooling(AccessStateRow state) {
    final remaining = _remaining(state);
    return remaining > Duration.zero ? PinCooldownFailure(remaining) : null;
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

  /// [state] after one more failed attempt, with the wait it earns: its
  /// duration and the boot-clock reading it runs from, kept apart from the
  /// count so that forgetting failures later never shortens it.
  AccessStateRow _charged(AccessStateRow state) {
    final attempts = state.failedAttempts.clamp(0, _maxEpoch) + 1;
    final earned = _cooldownMilliseconds(attempts);
    final boot = _clock.now()?.inMilliseconds;
    final until = earned == 0
        ? null
        : (DateTime.now().millisecondsSinceEpoch + earned).clamp(
            -_maxEpoch,
            _maxEpoch,
          );
    return state.copyWith(
      failedAttempts: attempts,
      lockedUntil: Value(until),
      cooldownMs: Value(earned),
      cooldownBootMs: Value(earned == 0 ? null : boot),
      cooldownBootId: Value(earned == 0 ? null : _clock.bootId()),
      // The first failure starts the hour after which one is forgotten.
      decayBootMs: Value(state.decayBootMs ?? boot),
      decayBootId: Value(
        state.decayBootMs == null ? _clock.bootId() : state.decayBootId,
      ),
    );
  }

  /// [state] owing no wait. A zero duration records that no wait is owed,
  /// whatever the count; a missing one is an earlier state, read from its
  /// count.
  AccessStateRow _withoutWait(AccessStateRow state) =>
      state.lockedUntil == null &&
          state.cooldownMs == 0 &&
          state.cooldownBootMs == null &&
          state.cooldownBootId == null
      ? state
      : state.copyWith(
          lockedUntil: const Value(null),
          cooldownMs: const Value(0),
          cooldownBootMs: const Value(null),
          cooldownBootId: const Value(null),
        );

  Future<String> _insertCredential(String pin) async {
    final salt = AccessVerifier.newSalt();
    final verifier = await AccessVerifier.derive(pin, salt);
    try {
      return await _insertVerifier(salt, verifier);
    } finally {
      // Wiped whether the write committed or failed.
      verifier.fillRange(0, verifier.length, 0);
    }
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

  /// The first PIN of the installation protects every view in this one
  /// transaction, or none: a refusal writes nothing. Its proof covers the
  /// secrets of every view. When it protects two views or more, Mirage starts
  /// and stays on.
  Future<SecretFailure?> _protectEveryView(
    String pin,
    AccessStateRow state,
  ) async {
    final refusal = await checkFirstProtection(FirstViewPin(pin));
    if (refusal != null) return refusal;
    await writeFirstProtection(FirstViewPin(pin), state: state);
    return null;
  }

  /// The caller holds the serialized inventory transaction. A refusal leaves
  /// every view and credential untouched.
  Future<SecretFailure?> checkFirstProtection(FirstViewPin protection) async {
    if (await _anyCredential()) return const PinRejectedFailure();
    final pins = [protection.pin, ?protection.own];
    for (final pin in pins) {
      if (refuseNewPin(pin) case final refusal?) return refusal;
    }
    final missing = await _guard.require(await everyViewSecrets(_database));
    if (missing != null) return missing;
    if (pins.any(PinStrength.isWeak) || protection.pin == protection.own) {
      return const PinRejectedFailure();
    }
    return null;
  }

  /// Applies a validated first protection in the same transaction.
  Future<void> writeFirstProtection(
    FirstViewPin protection, {
    AccessStateRow? state,
    String? newView,
  }) async {
    final previous = state ?? await _stateForUpdate();
    final views = await _views();
    final id = await _insertCredential(protection.pin);
    final own = protection.own;
    final separate = own == null ? null : await _insertCredential(own);
    if (separate != null && newView == null) throw const _InvalidAccessState();
    await _database
        .update(_database.views)
        .write(ViewsCompanion(credentialId: Value(id)));
    if (separate != null && newView != null) {
      await (_database.update(_database.views)
            ..where((view) => view.id.equals(newView)))
          .write(ViewsCompanion(credentialId: Value(separate)));
    }
    // All or none: a view the write did not reach, whatever kept it, rolls
    // the whole protection back.
    final missed = await _database
        .customSelect(
          'SELECT COUNT(*) AS n FROM views '
          'WHERE credential_id IS NULL OR credential_id != '
          'CASE WHEN id = ? THEN ? ELSE ? END',
          variables: [
            Variable(separate == null ? null : newView),
            Variable(separate),
            Variable(id),
          ],
        )
        .getSingle();
    if (missed.read<int>('n') != 0) throw const _InvalidAccessState();
    final next = previous.copyWith(
      failedAttempts: 0,
      lockedUntil: const Value(null),
      cooldownMs: const Value(null),
      cooldownBootMs: const Value(null),
      cooldownBootId: const Value(null),
      decayBootMs: const Value(null),
      decayBootId: const Value(null),
      mirageActive: previous.mirageActive || views.length >= 2,
    );
    await _database.update(_database.accessState).replace(next);
    _remaining(next);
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
    final state = _settled(_decayed(_captured(stored)));
    if (!identical(state, stored)) {
      await _database.update(_database.accessState).replace(state);
    }
    return state;
  }

  /// [state] with the wait its count earns recorded as its own duration, when
  /// it was written before that duration existed, so that forgetting
  /// failures afterwards cannot erase it.
  AccessStateRow _captured(AccessStateRow state) => state.cooldownMs != null
      ? state
      : state.copyWith(cooldownMs: Value(_earned(state)));

  /// [state] with one failed attempt forgotten per full hour of boot-clock
  /// time since its anchor, the leftover part of an hour kept. After a reboot
  /// the clock restarts below the anchor, and only the time since boot
  /// counts, which never overstates the time that passed. The wall clock is
  /// never read, so changing it speeds nothing up; an unreadable clock
  /// forgets nothing.
  AccessStateRow _decayed(AccessStateRow state) {
    if (state.failedAttempts <= 0) {
      return state.decayBootMs == null && state.decayBootId == null
          ? state
          : state.copyWith(
              decayBootMs: const Value(null),
              decayBootId: const Value(null),
            );
    }
    final now = _clock.now()?.inMilliseconds;
    if (now == null) return state;
    final boot = _clock.bootId();
    final anchor = state.decayBootMs;
    if (anchor == null) {
      return state.copyWith(decayBootMs: Value(now), decayBootId: Value(boot));
    }
    final elapsed = _elapsedSince(anchor, state.decayBootId, now, boot);
    final hours = elapsed ~/ _hourMs;
    // The anchor moves into this boot, keeping the leftover part of an hour.
    final rebased = now - elapsed % _hourMs;
    if (hours == 0) {
      return rebased == anchor && boot == state.decayBootId
          ? state
          : state.copyWith(
              decayBootMs: Value(rebased),
              decayBootId: Value(boot),
            );
    }
    final left = math.max(0, state.failedAttempts - hours);
    return state.copyWith(
      failedAttempts: left,
      decayBootMs: Value(left == 0 ? null : rebased),
      decayBootId: Value(left == 0 ? null : boot),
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
    final remaining = _remaining(state);
    return AccessAttempt(
      accepted: accepted,
      failedAttempts: state.failedAttempts,
      // Derived from the wait still owed, so a deadline is reported exactly
      // while one applies.
      lockedUntil: remaining > Duration.zero
          ? DateTime.now().add(remaining)
          : null,
      remaining: remaining,
    );
  }

  /// The wait the last failure earned, in milliseconds, or 0 when none is
  /// owed. A state recorded without that duration (imported, or written
  /// before it existed) earns what its attempt count earns.
  int _earned(AccessStateRow state) {
    final earned = state.cooldownMs;
    if (earned != null) return earned.clamp(0, _maxCooldownMs);
    return _cooldownMilliseconds(state.failedAttempts);
  }

  /// The wait still owed. It runs on the boot clock from the reading taken
  /// when it was earned, so a restart neither restarts nor skips it and the
  /// wall clock cannot shorten it. After a reboot only the time since boot
  /// counts, which never overstates what passed.
  ///
  /// A wait without a boot reading (an imported state, or a clock that could
  /// not be read) has no trusted elapsed time in a new process: it runs in
  /// full from this process's first observation, on its monotonic stopwatch
  /// alone.
  Duration _remaining(AccessStateRow state) {
    final earned = _earned(state);
    if (earned == 0) return Duration.zero;
    final anchor = state.cooldownBootMs;
    final anchorBoot = state.cooldownBootId;
    final wait = (
      until: state.lockedUntil,
      earned: state.cooldownMs,
      anchor: anchor,
      anchorBoot: anchorBoot,
    );
    final now = _clock.now()?.inMilliseconds;
    final boot = _clock.bootId();
    // Sampled after the boot reading: the remainder stored below is never
    // dated earlier than the reading it comes from, so a pause between the two
    // reads is not credited again by the stopwatch.
    final process = _clock.processElapsed().inMilliseconds;
    // A boot reading counts only when both boots are named: a reading from an
    // unnamed boot may come from before a restart.
    if (anchor != null && anchorBoot != null && now != null && boot != null) {
      final elapsed = anchorBoot == boot && now >= anchor ? now - anchor : now;
      final remaining = (earned - elapsed).clamp(0, earned);
      _lastSeen = (wait: wait, remaining: remaining, at: process);
      return Duration(milliseconds: remaining);
    }
    // Only the time this process measured counts: the wall clock can be set
    // back or forward, so it never decides how much of the wait is left. The
    // wait resumes from what this process last saw of it, so a boot clock
    // failing for a moment does not start it over; a wait this process never
    // saw runs in full from now.
    final seen = _lastSeen;
    if (seen == null || seen.wait != wait) {
      _lastSeen = (wait: wait, remaining: earned, at: process);
      return Duration(milliseconds: earned);
    }
    return Duration(
      milliseconds: (seen.remaining - (process - seen.at)).clamp(0, earned),
    );
  }

  /// [state] as the write paths keep it: a wait without a boot reading gets
  /// one now and runs in full from here, and a wait that has elapsed is
  /// cleared, so it can never come back after a relaunch.
  AccessStateRow _settled(AccessStateRow state) {
    if (_earned(state) == 0) return _withoutWait(state);
    // Served, by whichever clock this state is timed on: recorded at once.
    final remaining = _remaining(state).inMilliseconds;
    if (remaining == 0) return _withoutWait(state);
    if (state.cooldownBootMs != null && state.cooldownBootId != null) {
      return state;
    }
    // Not anchored in a named boot: anchor what is left now, when this boot
    // can be named, so later processes of this boot continue it.
    final now = _clock.now()?.inMilliseconds;
    final boot = _clock.bootId();
    if (now == null || boot == null) return state;
    return state.copyWith(
      cooldownMs: Value(remaining),
      cooldownBootMs: Value(now),
      cooldownBootId: Value(boot),
      lockedUntil: Value(
        (DateTime.now().millisecondsSinceEpoch + remaining).clamp(
          -_maxEpoch,
          _maxEpoch,
        ),
      ),
    );
  }

  /// Boot-clock time since [anchor], read in boot [anchorBoot], never more
  /// than really passed: within the same boot, the difference of the
  /// readings; in another boot, only the time since this boot, since what
  /// passed before the restart is unknown. When a boot cannot be named, a
  /// reading below the anchor is taken for another boot.
  static int _elapsedSince(
    int anchor,
    String? anchorBoot,
    int now,
    String? boot,
  ) {
    final sameBoot = anchorBoot != null && boot != null
        ? anchorBoot == boot
        : now >= anchor;
    return sameBoot && now >= anchor ? now - anchor : now;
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

/// What a proposal decided, before the views it is for are written.
@internal
sealed class ProposalDecision {
  @internal
  const ProposalDecision();
}

@internal
final class ProposalRefused extends ProposalDecision {
  final SecretFailure failure;

  @internal
  const ProposalRefused(this.failure);
}

/// A proposal admitted: it joins [matched], rewrites [rewrite] with
/// [verifier], or writes a new row from [salt] and [verifier].
@internal
final class ProposalAdmitted extends ProposalDecision {
  final String? matched;
  final String? rewrite;
  final Uint8List? salt;
  final Uint8List? verifier;

  const ProposalAdmitted._({
    this.matched,
    this.rewrite,
    this.salt,
    this.verifier,
  });

  /// Zeroes the verifier this decision carries, if any.
  void discard() {
    final bytes = verifier;
    if (bytes != null) bytes.fillRange(0, bytes.length, 0);
  }
}

final class _InvalidAccessState implements Exception {
  const _InvalidAccessState();
}
