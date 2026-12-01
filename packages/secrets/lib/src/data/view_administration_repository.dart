import 'dart:math';

import 'package:drift/drift.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

import '../domain/domain.dart';
import 'access_repository.dart' show Refused, everyViewSecrets, reauthenticated;
import 'backup_guard.dart';
import 'credential_ledger.dart';
import 'boundary.dart';
import 'secrets_database.dart';
import 'secrets_database.drift.dart';
import 'view_format.dart' show multiViewSupported;

/// Changes to the set of views, always decided from the view in use and the
/// views the session opened. A caller names views by id, and an id is only an
/// address: [opened] is what grants the right.
///
/// Typed refusals here are outcomes of reading the memberships, not translated
/// exceptions, like the inventory's own.
final class ViewAdministrationRepository {
  final SecretsDatabase _database;
  final BackupGuard _guard;
  final CredentialLedger _ledger;

  @internal
  const ViewAdministrationRepository(this._database, this._guard, this._ledger);

  /// Makes a view holding the given members of [source], protected as
  /// [protection] says, in one transaction: the view, its members, the
  /// credentials and the backup decision commit together or not at all. Each
  /// member must already belong to [source]: the source view is the
  /// authorized capability for what it shares.
  ///
  /// A PIN of the view's own is a proposal compared against the credentials
  /// outside [opened]; a new view with one starts with background off.
  /// Returns the view and the credentials the session now holds.
  Future<Result<({ViewSummary view, Set<String> credentials}), SecretFailure>>
  create({
    required String source,
    required String name,
    required Set<Fingerprint> secrets,
    required Set<String> publicWallets,
    required ViewProtection protection,
    required Set<String> opened,
    required String? currentPin,
  }) async {
    // A build that supports one view never writes a second: the file would
    // then be unreadable to the next start of that same build.
    if (!multiViewSupported) return const Err(ViewsUnsupportedFailure());
    final clean = _validName(name);
    if (clean == null) return const Err(InvalidViewNameFailure());
    final id = _newId();
    // A PIN of the view's own is compared with every credential: the
    // session first proves the PIN of the view in use, counted like an
    // unlock. Inheriting, or the first PIN, compares nothing yet.
    return reauthenticated(
      _database,
      _ledger,
      viewId: source,
      currentPin: currentPin,
      verify: protection is OwnProtection,
      catalogueChanged: (created) => created.changed,
      command: () async {
        final held = await _members(source);
        final wanted = [
          for (final secret in secrets) 'secret:${secret.hex}',
          for (final wallet in publicWallets) 'wallet:$wallet',
        ];
        if (!wanted.every(held.contains)) {
          throw const Refused(secretNotInViewFailure);
        }
        await _ledger.checkAllOrNone();
        final views = await _database.select(_database.views).get();
        final sourceRow = views.where((view) => view.id == source);
        if (sourceRow.isEmpty) throw const _NoSuchView();
        final inherited = sourceRow.first.credentialId;
        final protectedNow = inherited != null;
        final guarded = switch (protection) {
          InheritedProtection() =>
            protectedNow ? secrets : const <Fingerprint>{},
          EveryViewProtection() || SplitProtection() when !protectedNow => {
            ...await everyViewSecrets(_database),
            ...secrets,
          },
          OwnProtection() when protectedNow => secrets,
          _ => throw const Refused(ViewProtectionConflictFailure()),
        };
        final refusal = await _guard.require(guarded);
        if (refusal != null) throw Refused(refusal);
        await _database
            .into(_database.views)
            .insert(ViewsCompanion.insert(id: id, name: clean));
        for (final member in wanted) {
          await _database
              .into(_database.viewMembers)
              .insert(ViewMembersCompanion.insert(viewId: id, member: member));
        }
        final granted = <String>{};
        Future<String> settle(String pin, Set<String> session) async {
          final written = await _ledger.settle(
            await _ledger.propose(pin, session),
          );
          if (written.granted) granted.add(written.id);
          return written.id;
        }

        final String? own;
        switch (protection) {
          case InheritedProtection():
            own = inherited;
          case EveryViewProtection(:final pin):
            own = await settle(pin, opened);
            await _protectEveryView(own, except: id);
          case SplitProtection(:final everyView, own: final pin):
            final every = await settle(everyView, opened);
            await _protectEveryView(every, except: id);
            own = await settle(pin, {...opened, ...granted});
          case OwnProtection(:final pin):
            own = await settle(pin, opened);
        }
        final separate =
            protection is SplitProtection || protection is OwnProtection;
        await (_database.update(
          _database.views,
        )..where((view) => view.id.equals(id))).write(
          ViewsCompanion(
            credentialId: Value(own),
            backgroundEnabled: Value(!separate),
          ),
        );
        await _ledger.checkAllOrNone();
        return (
          view: ViewSummary(
            id: ViewId(id),
            name: clean,
            isProtected: own != null,
            backgroundEnabled: !separate,
          ),
          credentials: granted,
          changed: wanted.isNotEmpty,
        );
      },
    ).then(
      (result) => result.map(
        (created) => (view: created.view, credentials: created.credentials),
      ),
    );
  }

  /// The secrets [create] would have to prove for [secrets], with a PIN of
  /// the new view's own or not. Read only and PIN-free: [create] decides
  /// again under the write lock.
  Future<Result<List<Fingerprint>, SecretFailure>> unbackedFor({
    required String source,
    required Set<Fingerprint> secrets,
    required bool withPin,
  }) async {
    final candidates = await boundary(() async {
      final view = await (_database.select(
        _database.views,
      )..where((row) => row.id.equals(source))).getSingleOrNull();
      if (view == null) throw const _NoSuchView();
      // Like create: only seeds of the view in use are judged, so the
      // preflight never tells anything about a seed another view holds.
      final held = await _members(source);
      if (!secrets.every((secret) => held.contains('secret:${secret.hex}'))) {
        return null;
      }
      final protectedNow = view.credentialId != null;
      if (!protectedNow && withPin) {
        return {...await everyViewSecrets(_database), ...secrets};
      }
      return protectedNow ? secrets : const <Fingerprint>{};
    }, orElse: FetchSecretFailure.new);
    return switch (candidates) {
      Ok(value: final Set<Fingerprint> value) => _guard.missing(value),
      Ok() => const Err(secretNotInViewFailure),
      Err(:final failure) => Err(failure),
    };
  }

  Future<void> _protectEveryView(String credential, {required String except}) =>
      (_database.update(_database.views)
            ..where((view) => view.id.equals(except).not()))
          .write(ViewsCompanion(credentialId: Value(credential)));

  Future<Result<void, SecretFailure>> rename(String id, String name) async {
    final clean = _validName(name);
    if (clean == null) return const Err(InvalidViewNameFailure());
    return boundary(
      () => inventoryWriteTransaction(_database, () async {
        await (_database.update(_database.views)
              ..where((view) => view.id.equals(id)))
            .write(ViewsCompanion(name: Value(clean)));
      }),
      orElse: StoreSecretFailure.new,
    );
  }

  /// Deletes [id], its memberships and its public wallets. The last view stays,
  /// and so does a view holding a seed no other view holds.
  Future<Result<void, SecretFailure>> delete(String id) async {
    SecretFailure? refused;
    final result = await boundary(
      () => inventoryWriteTransaction(_database, () async {
        await serializeInventoryWrites(_database);
        final views = await _database.select(_database.views).get();
        final target = views.where((view) => view.id == id).firstOrNull;
        if (target == null) throw const _NoSuchView();
        if (views.length < 2) {
          refused = const LastViewFailure();
          return false;
        }
        final members = await _members(id);
        final others = <String>{};
        for (final view in views.where((view) => view.id != id)) {
          others.addAll(await _members(view.id));
        }
        if (members.any(
          (member) => member.startsWith('secret:') && !others.contains(member),
        )) {
          refused = const ViewHoldsSecretsFailure();
          return false;
        }
        for (final member in members.where((m) => m.startsWith('wallet:'))) {
          if (others.contains(member)) continue;
          await (_database.delete(
            _database.wallets,
          )..where((wallet) => wallet.id.equals(member.substring(7)))).go();
        }
        await (_database.delete(
          _database.viewMembers,
        )..where((row) => row.viewId.equals(id))).go();
        await _database.customStatement(
          'UPDATE access_state SET last_view_id = NULL WHERE last_view_id = ?',
          [id],
        );
        await (_database.delete(
          _database.views,
        )..where((view) => view.id.equals(id))).go();
        // A credential left with no view goes in the same transaction, and
        // with it every skipped set that listed it.
        final credential = target.credentialId;
        if (credential != null) await _ledger.deleteIfUnused(credential);
        return members.isNotEmpty;
      }, catalogueChanged: (changed) => changed),
      orElse: StoreSecretFailure.new,
    );
    final refusal = refused;
    return refusal == null ? result.map((_) {}) : Err(refusal);
  }

  /// Adds a seed held by [source] to [target]. A protected target takes it only
  /// with a tested backup (D66, D97), decided under the same write lock.
  Future<Result<void, SecretFailure>> attach({
    required String source,
    required String target,
    required Fingerprint secret,
  }) async {
    if (!multiViewSupported) return const Err(ViewsUnsupportedFailure());
    SecretFailure? refused;
    final result = await boundary(
      () => inventoryWriteTransaction(_database, () async {
        await serializeInventoryWrites(_database);
        final member = 'secret:${secret.hex}';
        if (!(await _members(source)).contains(member)) {
          refused = secretNotInViewFailure;
          return false;
        }
        final view = await (_database.select(
          _database.views,
        )..where((row) => row.id.equals(target))).getSingleOrNull();
        if (view == null) throw const _NoSuchView();
        if ((await _members(target)).contains(member)) return false;
        if (view.credentialId != null) {
          final held = await viewSecrets(_database, target);
          refused = await _guard.require(
            [...held, secret],
            newSecrets: {secret},
          );
          if (refused != null) return false;
        }
        await _database
            .into(_database.viewMembers)
            .insertOnConflictUpdate(
              ViewMembersCompanion.insert(viewId: target, member: member),
            );
        return true;
      }, catalogueChanged: (changed) => changed),
      orElse: StoreSecretFailure.new,
    );
    final refusal = refused;
    return refusal == null ? result.map((_) {}) : Err(refusal);
  }

  /// Removes [secret] from [view] without touching the seed or its wallets.
  /// Refused when no other view would hold it.
  Future<Result<void, SecretFailure>> detach({
    required String view,
    required Fingerprint secret,
  }) async {
    SecretFailure? refused;
    final result = await boundary(
      () => inventoryWriteTransaction(_database, () async {
        await serializeInventoryWrites(_database);
        final member = 'secret:${secret.hex}';
        final others =
            await (_database.select(_database.viewMembers)..where(
                  (row) =>
                      row.member.equals(member) & row.viewId.equals(view).not(),
                ))
                .get();
        if (others.isEmpty) {
          refused = const ViewHoldsSecretsFailure();
          return false;
        }
        final removed =
            await (_database.delete(_database.viewMembers)..where(
                  (row) => row.member.equals(member) & row.viewId.equals(view),
                ))
                .go();
        return removed > 0;
      }, catalogueChanged: (changed) => changed),
      orElse: StoreSecretFailure.new,
    );
    final refusal = refused;
    return refusal == null ? result.map((_) {}) : Err(refusal);
  }

  Future<Set<String>> _members(String view) async => {
    for (final row in await (_database.select(
      _database.viewMembers,
    )..where((row) => row.viewId.equals(view))).get())
      row.member,
  };

  static String? _validName(String name) {
    final clean = name.trim();
    if (clean.isEmpty ||
        clean.length > 64 ||
        clean.contains(RegExp(r'[\r\n]'))) {
      return null;
    }
    return clean;
  }

  static String _newId() {
    final random = Random.secure();
    return 'view-${[for (var i = 0; i < 8; i++) random.nextInt(256).toRadixString(16).padLeft(2, '0')].join()}';
  }
}

final class _NoSuchView implements Exception {
  const _NoSuchView();
}
