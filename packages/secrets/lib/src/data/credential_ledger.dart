import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:meta/meta.dart';

import '../crypto/access_verifier.dart';
import '../domain/access_attempt.dart';
import 'secrets_database.dart';
import 'secrets_database.drift.dart';
import 'view_format.dart' show multiViewSupported;

/// A PIN proposed in a session, compared like an unlock entry against the
/// credentials the session did not open.
final class CredentialProposal {
  /// The credential the PIN already belongs to, or null for a new row.
  final String? join;

  /// Credentials not opened by the session and skipped because they were in
  /// their cooldown: the comparison they are owed is charged at the next
  /// unlock that matches the row this proposal writes.
  final Set<String> skipped;

  final Uint8List _salt;
  final Uint8List _verifier;

  const CredentialProposal._(
    this.join,
    this.skipped,
    this._salt,
    this._verifier,
  );
}

/// The per-credential failure counters and the comparison of a PIN against
/// every credential. Every method runs inside the caller's transaction, after
/// the caller took the write lock, so a guess and its accounting commit
/// together.
final class CredentialLedger {
  static const _maxEpoch = 8640000000000000;
  static const _attemptIncrementMs = 30000;

  final SecretsDatabase _database;

  /// The monotonic start of each credential's cooldown as this process first
  /// saw it. A new process, or a write from another connection, has no trusted
  /// elapsed time and applies the full delay from its first observation.
  final _cooldowns = <String, ({int attempts, int? until, Stopwatch watch})>{};

  @internal
  CredentialLedger(this._database);

  /// The credentials some view uses, ordered by id. A row no view references
  /// protects nothing and is never compared.
  Future<List<Credential>> rows() async {
    final rows =
        await (_database.select(_database.credentials)
              ..where(
                (c) => c.id.isInQuery(
                  _database.selectOnly(_database.views)
                    ..addColumns([_database.views.credentialId])
                    ..where(_database.views.credentialId.isNotNull()),
                ),
              )
              ..orderBy([(c) => OrderingTerm.asc(c.id)]))
            .get();
    for (final row in rows) {
      if (!AccessVerifier.supports(
        storedScheme: row.scheme,
        storedParams: row.params,
        salt: row.salt,
        verifier: row.verifier,
      )) {
        throw const InvalidAccessState();
      }
    }
    return rows;
  }

  /// [rows] with each deadline bounded by the cooldown its attempts earn from
  /// now, the bound written back. A deadline set while the device clock ran
  /// ahead would otherwise lock the PIN until that date once the clock is
  /// restored. Call under the write lock.
  Future<List<Credential>> bounded(List<Credential> rows) async {
    final result = <Credential>[];
    for (final row in rows) {
      final next = _bounded(row);
      if (!identical(next, row)) await write(next);
      result.add(next);
    }
    return result;
  }

  /// Whether [row] is in its cooldown: derived like any other, never compared.
  bool cooling(Credential row) => remaining(row) > Duration.zero;

  /// Derives [candidate] against every row, then compares the rows in
  /// [comparable] only. Every row costs one derivation whatever the outcome.
  Future<Set<String>> matches(
    String candidate,
    List<Credential> rows,
    Set<String> comparable,
  ) async {
    final matched = <String>{};
    for (final row in rows) {
      final output = await AccessVerifier.derive(candidate, row.salt);
      if (comparable.contains(row.id) &&
          AccessVerifier.equals(output, row.verifier)) {
        matched.add(row.id);
      }
      output.fillRange(0, output.length, 0);
    }
    return matched;
  }

  /// Verifies [current] like an unlock entry: every credential derived, those
  /// not cooling compared. It is accepted only when it matches [id], the
  /// credential of the view in use, which alone is forgiven and settles what
  /// it owes, as an unlock of it would. Any other outcome, a match on another
  /// credential included, charges every compared credential once and forgives
  /// nothing. Returns null when accepted, else the
  /// refusal: its remaining time is the installation-wide value the unlock
  /// status shows, so it tells nothing about any one credential. A missing
  /// [current] is refused with no comparison, no charge and no deadline.
  Future<({Duration? remaining})?> verifyCurrent(
    String? current,
    String id,
  ) async {
    if (current == null) return (remaining: null);
    final rows = await bounded(await this.rows());
    if (!rows.any((row) => row.id == id)) throw const InvalidAccessState();
    final byId = {for (final row in rows) row.id: row};
    final compared = {
      for (final row in rows)
        if (!cooling(row)) row.id,
    };
    final matched = await matches(current, rows, compared);
    // Only the credential of the view in use can pass. Anything else,
    // including a match on another credential, is a miss for every compared
    // credential, so the two leave the same state and the same answer.
    if (!matched.contains(id)) {
      for (final changed in compared) {
        final row = byId[changed];
        if (row != null) await write(charged(row));
      }
      final after = await this.rows();
      return (remaining: attempt(after, accepted: false).remaining);
    }
    final settled = unlockOutcome(
      compared: compared,
      matched: matched,
      listings: {id: await skips(id)},
    );
    final outcome = (
      charged: settled.charged,
      forgiven: {id},
      unlisted: settled.unlisted,
    );
    for (final (listing, listed) in outcome.unlisted) {
      await unlist(listing, listed);
    }
    for (final changed in outcome.charged) {
      final row = byId[changed];
      if (row != null) byId[changed] = charged(row);
    }
    for (final changed in outcome.forgiven) {
      final row = byId[changed];
      if (row != null) byId[changed] = forgiven(row);
    }
    for (final changed in {...outcome.charged, ...outcome.forgiven}) {
      final row = byId[changed];
      if (row != null) await write(row);
    }
    return null;
  }

  /// What an unlock does to the counters: with no match every compared
  /// credential is charged. With a match the matching credentials are
  /// forgiven, and each credential that a matching row lists, that was
  /// compared and did not match, is charged once (C2); a listed credential
  /// that matched is unlisted and never charged (C1). Listed credentials that
  /// were not compared, because they cool, stay listed.
  static ({
    Set<String> charged,
    Set<String> forgiven,
    Set<(String, String)> unlisted,
  })
  unlockOutcome({
    required Set<String> compared,
    required Set<String> matched,
    required Map<String, Set<String>> listings,
  }) {
    if (matched.isEmpty) {
      return (charged: {...compared}, forgiven: {}, unlisted: {});
    }
    final charged = <String>{};
    final unlisted = <(String, String)>{};
    for (final id in matched) {
      for (final listed in listings[id] ?? const <String>{}) {
        if (!compared.contains(listed)) continue;
        unlisted.add((id, listed));
        if (!matched.contains(listed)) charged.add(listed);
      }
    }
    return (charged: charged, forgiven: {...matched}, unlisted: unlisted);
  }

  /// [row] after one more refused entry.
  Credential charged(Credential row) {
    final attempts = row.failedAttempts.clamp(0, _maxEpoch) + 1;
    final cooldown = _cooldownMilliseconds(attempts);
    return row.copyWith(
      failedAttempts: attempts,
      lockedUntil: Value(
        cooldown == 0
            ? null
            : (DateTime.now().millisecondsSinceEpoch + cooldown).clamp(
                -_maxEpoch,
                _maxEpoch,
              ),
      ),
    );
  }

  /// [row] after it matched.
  Credential forgiven(Credential row) =>
      row.copyWith(failedAttempts: 0, lockedUntil: const Value(null));

  /// Writes the counter and deadline of [row], nothing else.
  Future<void> write(Credential row) =>
      (_database.update(
        _database.credentials,
      )..where((c) => c.id.equals(row.id))).write(
        CredentialsCompanion(
          failedAttempts: Value(row.failedAttempts),
          lockedUntil: Value(row.lockedUntil),
        ),
      );

  /// Compares [pin] like an unlock entry against the credentials outside
  /// [opened]: a credential in its cooldown is skipped, never waited for; the
  /// others are charged if none matches, or the match is forgiven.
  ///
  /// The credentials of [opened] are compared too, with no accounting of
  /// their own: the session already holds their PINs, so a match teaches it
  /// nothing, and like any match it charges no other credential. A PIN equal
  /// to one of them joins it, preferred to an unopened match.
  ///
  /// Every row is derived and the fresh verifier always is, so a match and a
  /// non-match cost the same number of derivations.
  Future<CredentialProposal> propose(String pin, Set<String> opened) async {
    final rows = await bounded(await this.rows());
    final salt = AccessVerifier.newSalt();
    final verifier = await AccessVerifier.derive(pin, salt);
    final skipped = <String>{};
    final compared = <String>{};
    final held = <String>{};
    for (final row in rows) {
      if (opened.contains(row.id)) {
        held.add(row.id);
        continue;
      }
      (cooling(row) ? skipped : compared).add(row.id);
    }
    final matched = await matches(pin, rows, {...held, ...compared});
    final unopened = matched.intersection(compared);
    // Like an unlock: a PIN that matches any credential charges none, and
    // forgives the unopened ones it matched.
    for (final row in rows) {
      if (!compared.contains(row.id)) continue;
      await write(
        matched.isEmpty
            ? charged(row)
            : unopened.contains(row.id)
            ? forgiven(row)
            : row,
      );
    }
    final own = [...matched.intersection(held)]..sort();
    final join = own.firstOrNull ?? ([...unopened]..sort()).firstOrNull;
    return CredentialProposal._(join, skipped, salt, verifier);
  }

  /// Writes what [proposal] decided and returns the credential it names: the
  /// joined row, [rewrite] given the new PIN, or a new row. The skipped set is
  /// recorded on that row. [granted] is true unless the PIN joined an existing
  /// credential: a row this session wrote counts as opened, a joined one does
  /// not until a real unlock.
  Future<({String id, bool granted})> settle(
    CredentialProposal proposal, {
    String? rewrite,
  }) async {
    try {
      final join = proposal.join;
      final String target;
      if (join != null) {
        target = join;
      } else if (rewrite != null) {
        target = rewrite;
        await (_database.update(
          _database.credentials,
        )..where((c) => c.id.equals(rewrite))).write(
          CredentialsCompanion(
            scheme: const Value(AccessVerifier.scheme),
            salt: Value(proposal._salt),
            params: const Value(AccessVerifier.params),
            verifier: Value(proposal._verifier),
            failedAttempts: const Value(0),
            lockedUntil: const Value(null),
          ),
        );
        // The skipped set of the previous PIN described comparisons that PIN
        // owed; it no longer exists.
        await clearSkips(rewrite);
      } else {
        target = newCredentialId();
        await _database
            .into(_database.credentials)
            .insert(
              CredentialsCompanion.insert(
                id: target,
                scheme: AccessVerifier.scheme,
                salt: proposal._salt,
                params: AccessVerifier.params,
                verifier: proposal._verifier,
              ),
            );
      }
      for (final skipped in proposal.skipped) {
        if (skipped == target) continue;
        await _database
            .into(_database.credentialSkips)
            .insert(
              CredentialSkipsCompanion.insert(
                credentialId: target,
                skippedId: skipped,
              ),
              mode: InsertMode.insertOrIgnore,
            );
      }
      return (id: target, granted: join == null);
    } finally {
      proposal._verifier.fillRange(0, proposal._verifier.length, 0);
    }
  }

  /// Forgets every comparison [id] owes.
  Future<void> clearSkips(String id) => (_database.delete(
    _database.credentialSkips,
  )..where((s) => s.credentialId.equals(id))).go();

  /// The credentials [id] lists as skipped.
  Future<Set<String>> skips(String id) async => {
    for (final row in await (_database.select(
      _database.credentialSkips,
    )..where((s) => s.credentialId.equals(id))).get())
      row.skippedId,
  };

  Future<void> unlist(String id, String skipped) =>
      (_database.delete(_database.credentialSkips)..where(
            (s) => s.credentialId.equals(id) & s.skippedId.equals(skipped),
          ))
          .go();

  /// Moves every view of [from] to [into], keeps the union of their skipped
  /// sets and deletes [from], which leaves every skipped set with it.
  Future<void> merge({required String from, required String into}) async {
    await (_database.update(_database.views)
          ..where((v) => v.credentialId.equals(from)))
        .write(ViewsCompanion(credentialId: Value(into)));
    await _database.customStatement(
      'INSERT OR IGNORE INTO credential_skips (credential_id, skipped_id) '
      'SELECT ?, skipped_id FROM credential_skips '
      'WHERE credential_id = ? AND skipped_id <> ?',
      [into, from, into],
    );
    await deleteIfUnused(from);
  }

  /// Deletes [id] when no view uses it any more. Its skipped set and every
  /// listing of it go with the row.
  Future<bool> deleteIfUnused(String id) async {
    final users = await (_database.select(
      _database.views,
    )..where((v) => v.credentialId.equals(id))).get();
    if (users.isNotEmpty) return false;
    await (_database.delete(
      _database.credentials,
    )..where((c) => c.id.equals(id))).go();
    return true;
  }

  /// Protection is all or none: no view without a credential while another
  /// has one.
  Future<void> checkAllOrNone() async {
    final row = await _database.customSelect('''
      SELECT SUM(credential_id IS NULL) AS open,
             SUM(credential_id IS NOT NULL) AS closed
      FROM views
      ''').getSingle();
    if ((row.read<int?>('open') ?? 0) > 0 &&
        (row.read<int?>('closed') ?? 0) > 0) {
      throw const MixedProtection();
    }
  }

  /// What the unlock screen may show: the shortest remaining cooldown across
  /// [rows]. A build that supports several views shows no count, which would
  /// describe one credential to the holder of another.
  AccessAttempt attempt(List<Credential> rows, {required bool accepted}) {
    Credential? shortest;
    var least = Duration.zero;
    for (final row in rows) {
      final left = remaining(row);
      if (shortest == null || left < least) {
        shortest = row;
        least = left;
      }
    }
    // The deadline shown is the bounded one (M0). With several views, a
    // deadline whose cooldown is over says only that some credential once
    // cooled: it is not shown.
    final epoch =
        shortest == null || (multiViewSupported && least <= Duration.zero)
        ? null
        : _bounded(shortest).lockedUntil;
    return AccessAttempt(
      accepted: accepted,
      failedAttempts: shortest == null || multiViewSupported
          ? 0
          : shortest.failedAttempts,
      lockedUntil: epoch == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(epoch),
      remaining: least,
    );
  }

  Duration remaining(Credential row) {
    var entry = _cooldowns[row.id];
    if (entry == null ||
        entry.attempts != row.failedAttempts ||
        entry.until != row.lockedUntil) {
      entry = (
        attempts: row.failedAttempts,
        until: row.lockedUntil,
        watch: Stopwatch()..start(),
      );
      _cooldowns[row.id] = entry;
    }
    final cooldown = _cooldownMilliseconds(entry.attempts);
    final monotonic = cooldown - entry.watch.elapsedMilliseconds;
    final now = DateTime.now().millisecondsSinceEpoch;
    // A deadline written while the clock ran ahead never outlasts the delay
    // its attempt count earns.
    final wall = math.min((entry.until ?? now) - now, cooldown);
    return Duration(
      milliseconds: math.max(wall, monotonic).clamp(0, _maxEpoch),
    );
  }

  Credential _bounded(Credential row) {
    final until = row.lockedUntil;
    if (until == null) return row;
    final now = DateTime.now().millisecondsSinceEpoch;
    final cooldown = _cooldownMilliseconds(row.failedAttempts);
    if (until - now <= cooldown) return row;
    return row.copyWith(
      lockedUntil: Value(
        cooldown == 0 ? null : (now + cooldown).clamp(-_maxEpoch, _maxEpoch),
      ),
    );
  }

  static String newCredentialId() {
    final random = math.Random.secure();
    return 'credential-${[for (var i = 0; i < 8; i++) random.nextInt(256).toRadixString(16).padLeft(2, '0')].join()}';
  }

  static int _cooldownMilliseconds(int attempts) =>
      (attempts - 3).clamp(0, _maxEpoch ~/ _attemptIncrementMs) *
      _attemptIncrementMs;
}

/// A credential or view in a shape the access rules cannot read.
final class InvalidAccessState implements Exception {
  @internal
  const InvalidAccessState();
}

/// Some views have a credential and others none.
final class MixedProtection implements Exception {
  @internal
  const MixedProtection();
}
