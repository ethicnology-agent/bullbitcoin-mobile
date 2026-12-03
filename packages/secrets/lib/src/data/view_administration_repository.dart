import 'dart:math';

import 'package:drift/drift.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

import '../domain/domain.dart';
import '../public/custody_ports.dart';
import 'access_repository.dart';
import 'backup_guard.dart';
import 'boundary.dart';
import 'deletion_intent_repository.dart';
import 'secrets_database.dart';
import 'secrets_database.drift.dart';
import 'wallet_dependency_veto.dart';

/// Changes to the set of views, always decided from the view in use and the
/// views the session opened. A caller names views by id, and an id is only an
/// address: [opened] is what grants the right.
///
/// Typed refusals here are outcomes of reading the memberships, not translated
/// exceptions, like the inventory's own.
final class ViewAdministrationRepository {
  final SecretsDatabase _database;
  final BackupGuard _guard;
  final AccessRepository _access;

  @internal
  const ViewAdministrationRepository(this._database, this._guard, this._access);

  /// Makes a view holding the given members of [source], protected as
  /// [protection] says, in one transaction: the view, its members and its
  /// PIN commit together or not at all. Each member must already belong to
  /// [source]: the source view is the authorized capability for what it
  /// shares. The new view lists the wallets [source] lists of each seed and
  /// each of [publicWallets], with [source]'s properties for them; later
  /// changes in either view stay in that view.
  ///
  /// A protected new view needs a tested backup of the seeds it receives. A
  /// PIN of its own is refused before the first PIN, and otherwise is a
  /// proposal: it waits for the cooldown and spends one attempt. Two
  /// protected views turn Mirage on.
  Future<Result<ViewSummary, SecretFailure>> create({
    required String source,
    required String name,
    required Set<Fingerprint> secrets,
    required Set<String> publicWallets,
    ViewProtection protection = const ViewProtection.inherit(),
    required bool Function() stillCurrent,
  }) async {
    final clean = _validName(name);
    if (clean == null) return const Err(InvalidViewNameFailure());
    if (protection case ProposedViewPin(:final pin)) {
      if (AccessRepository.refuseNewPin(pin) case final refusal?) {
        return Err(refusal);
      }
    }
    SecretFailure? refused;
    var protected = false;
    final id = _newId();
    final result = await boundary(
      () => inventoryWriteTransaction(_database, () async {
        await serializeInventoryWrites(_database);
        if (!stillCurrent()) throw const InventorySessionEnded();
        final held = await _members(source);
        final wanted = [for (final secret in secrets) 'secret:${secret.hex}'];
        final listed = await _listed(source);
        final copied = [
          for (final wallet in listed)
            if (wallet.secret == null
                ? publicWallets.contains(wallet.id)
                : wanted.contains('secret:${wallet.secret}'))
              wallet,
        ];
        final watchOnly = {
          for (final wallet in listed)
            if (wallet.secret == null) wallet.id,
        };
        if (!wanted.every(held.contains) ||
            !publicWallets.every(watchOnly.contains)) {
          refused = secretNotInViewFailure;
          return false;
        }
        switch (protection) {
          case InheritedViewPin():
            protected = await _access.isViewProtected(source);
          case ProposedViewPin():
            refused = await _access.admitProposal();
            if (refused != null) return false;
            protected = true;
          case final FirstViewPin first:
            refused = await _access.checkFirstProtection(first);
            if (refused != null) return false;
            protected = true;
        }
        if (protected && protection is! FirstViewPin) {
          refused = await _guard.require(secrets);
          if (refused != null) return false;
        }
        ProposalAdmitted? admitted;
        if (protection case ProposedViewPin(:final pin)) {
          switch (await _access.decideForNewView(pin)) {
            case ProposalRefused(:final failure):
              // The attempt it spent commits; the view is never written.
              refused = failure;
              return false;
            case final ProposalAdmitted decided:
              admitted = decided;
          }
        }
        try {
          await _database
              .into(_database.views)
              .insert(ViewsCompanion.insert(id: id, name: clean));
          for (final member in wanted) {
            await _database
                .into(_database.viewMembers)
                .insert(
                  ViewMembersCompanion.insert(viewId: id, member: member),
                );
          }
          for (final wallet in copied) {
            await _database
                .into(_database.walletMembers)
                .insert(wallet.member.copyWith(viewId: id).toCompanion(false));
          }
          switch (protection) {
            case InheritedViewPin():
              await _access.inheritProtection(id, source);
            case ProposedViewPin():
              if (admitted == null) throw const _NoSuchView();
              await _access.proposeForNewView(admitted, id);
            case final FirstViewPin first:
              await _access.writeFirstProtection(first, newView: id);
          }
        } finally {
          // A decided verifier is wiped even if writing the view failed.
          admitted?.discard();
        }
        return wanted.isNotEmpty || copied.isNotEmpty;
      }, catalogueChanged: (changed) => changed),
      orElse: StoreSecretFailure.new,
    );
    if (refused case final refusal?) return Err(refusal);
    return result.map(
      (_) => ViewSummary(
        id: ViewId(id),
        name: clean,
        isProtected: protected,
        backgroundEnabled: true,
      ),
    );
  }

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

  /// Deletes [id] and its memberships. The last view stays. Every seed the
  /// view holds owes its tested backup, whether or not another view holds it.
  /// The wallets and seeds nothing holds any more are recorded for deletion,
  /// which the custody coordinator completes.
  Future<Result<void, SecretFailure>> delete(
    String id, {
    required ViewWalletDependencies? dependencies,
    required bool Function() stillCurrent,
  }) async {
    SecretFailure? refused;
    final result = await boundary(
      () => inventoryWriteTransaction(_database, () async {
        await serializeInventoryWrites(_database);
        if (!stillCurrent()) throw const InventorySessionEnded();
        final views = await _database.select(_database.views).get();
        final target = views.where((view) => view.id == id).firstOrNull;
        if (target == null) throw const _NoSuchView();
        if (views.length < 2) {
          refused = const LastViewFailure();
          return false;
        }
        final members = await _members(id);
        // Whether another view holds a seed never decides: every seed the
        // view lets go owes its tested backup, like any seed released.
        refused = await _guard.require(await viewSecrets(_database, id));
        if (refused != null) return false;
        final listed = await _listed(id);
        refused = await _walletRemovalVeto(listed, listed, dependencies);
        if (refused != null) return false;
        await (_database.delete(
          _database.walletMembers,
        )..where((row) => row.viewId.equals(id))).go();
        await (_database.delete(
          _database.viewMembers,
        )..where((row) => row.viewId.equals(id))).go();
        await _release(
          wallets: listed,
          seeds: {
            for (final member in members)
              if (member.startsWith('secret:')) member.substring(7),
            for (final wallet in listed) ?wallet.secret,
          },
        );
        await _database.customStatement(
          'UPDATE access_state SET last_view_id = NULL WHERE last_view_id = ?',
          [id],
        );
        await (_database.delete(
          _database.views,
        )..where((view) => view.id.equals(id))).go();
        final credential = target.credentialId;
        if (credential != null) {
          final remaining = await (_database.select(
            _database.views,
          )..where((view) => view.credentialId.equals(credential))).get();
          if (remaining.isEmpty) {
            await (_database.delete(
              _database.credentials,
            )..where((row) => row.id.equals(credential))).go();
          }
        }
        return members.isNotEmpty || listed.isNotEmpty;
      }, catalogueChanged: (changed) => changed),
      orElse: StoreSecretFailure.new,
    );
    final refusal = refused;
    return refusal == null ? result.map((_) {}) : Err(refusal);
  }

  /// Adds a seed held by [source] to [target], with the wallets [source] lists
  /// of it and [source]'s properties for each. A wallet [target] already lists
  /// keeps [target]'s properties, and a copied default flag yields to a
  /// default [target] already has on that network. A protected target takes a
  /// new seed only with a tested backup (D66, D97), decided under the same
  /// write lock.
  Future<Result<void, SecretFailure>> attach({
    required String source,
    required String target,
    required Fingerprint secret,
    required bool Function() stillCurrent,
  }) async {
    SecretFailure? refused;
    final result = await boundary(
      () => inventoryWriteTransaction(_database, () async {
        await serializeInventoryWrites(_database);
        if (!stillCurrent()) throw const InventorySessionEnded();
        final member = 'secret:${secret.hex}';
        if (!(await _members(source)).contains(member)) {
          refused = secretNotInViewFailure;
          return false;
        }
        final view = await (_database.select(
          _database.views,
        )..where((row) => row.id.equals(target))).getSingleOrNull();
        if (view == null) throw const _NoSuchView();
        final holds = (await _members(target)).contains(member);
        if (!holds && view.credentialId != null) {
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
        final present = await _listed(target);
        final listedIds = {for (final wallet in present) wallet.id};
        final defaults = {
          for (final wallet in present)
            if (wallet.member.isDefault) wallet.network,
        };
        var copied = false;
        for (final wallet in await _listed(source)) {
          if (wallet.secret != secret.hex || listedIds.contains(wallet.id)) {
            continue;
          }
          final isDefault =
              wallet.member.isDefault && defaults.add(wallet.network);
          await _database
              .into(_database.walletMembers)
              .insert(
                wallet.member
                    .copyWith(viewId: target, isDefault: isDefault)
                    .toCompanion(false),
              );
          copied = true;
        }
        return !holds || copied;
      }, catalogueChanged: (changed) => changed),
      orElse: StoreSecretFailure.new,
    );
    final refusal = refused;
    return refusal == null ? result.map((_) {}) : Err(refusal);
  }

  /// Removes [secret] and the wallets of it from [view]. The seed owes its
  /// tested backup, whether or not another view holds it: the outcome never
  /// tells. What nothing holds any more is recorded for deletion, which the
  /// custody coordinator completes.
  Future<Result<void, SecretFailure>> detach({
    required String view,
    required Fingerprint secret,
    required ViewWalletDependencies? dependencies,
    required bool Function() stillCurrent,
  }) async {
    SecretFailure? refused;
    final result = await boundary(
      () => inventoryWriteTransaction(_database, () async {
        await serializeInventoryWrites(_database);
        if (!stillCurrent()) throw const InventorySessionEnded();
        final member = 'secret:${secret.hex}';
        if (!(await _members(view)).contains(member)) {
          refused = secretNotInViewFailure;
          return false;
        }
        refused = await _guard.require([secret]);
        if (refused != null) return false;
        final listed = await _listed(view);
        final released = [
          for (final wallet in listed)
            if (wallet.secret == secret.hex) wallet,
        ];
        refused = await _walletRemovalVeto(listed, released, dependencies);
        if (refused != null) return false;
        await (_database.delete(_database.viewMembers)..where(
              (row) => row.member.equals(member) & row.viewId.equals(view),
            ))
            .go();
        for (final wallet in released) {
          await (_database.delete(_database.walletMembers)..where(
                (row) =>
                    row.viewId.equals(view) & row.walletId.equals(wallet.id),
              ))
              .go();
        }
        await _release(wallets: released, seeds: {secret.hex});
        return true;
      }, catalogueChanged: (changed) => changed),
      orElse: StoreSecretFailure.new,
    );
    final refusal = refused;
    return refusal == null ? result.map((_) {}) : Err(refusal);
  }

  /// Lets [view] go of [secret] when no wallet of [view] uses it, once its
  /// tested backup is verified, whatever other views hold. A seed nothing
  /// holds any more is recorded for deletion.
  Future<Result<void, SecretFailure>> release({
    required String view,
    required Fingerprint secret,
    required bool Function() stillCurrent,
  }) async {
    SecretFailure? refused;
    final result = await boundary(
      () => inventoryWriteTransaction(_database, () async {
        await serializeInventoryWrites(_database);
        if (!stillCurrent()) throw const InventorySessionEnded();
        final member = 'secret:${secret.hex}';
        if (!(await _members(view)).contains(member)) {
          refused = secretNotInViewFailure;
          return false;
        }
        if ((await _listed(view))
            .any((wallet) => wallet.secret == secret.hex)) {
          refused = const SecretInUseFailure();
          return false;
        }
        refused = await _guard.requireTested(secret);
        if (refused != null) return false;
        await (_database.delete(_database.viewMembers)..where(
              (row) => row.member.equals(member) & row.viewId.equals(view),
            ))
            .go();
        await _release(wallets: const [], seeds: {secret.hex});
        return true;
      }, catalogueChanged: (changed) => changed),
      orElse: StoreSecretFailure.new,
    );
    final refusal = refused;
    return refusal == null ? result.map((_) {}) : Err(refusal);
  }

  /// Records the deletion of each of [wallets] no view lists any more, and
  /// of each of [seeds] nothing holds any more.
  Future<void> _release({
    required Iterable<_Listed> wallets,
    required Set<String> seeds,
  }) async {
    final intents = DeletionIntentRepository(_database);
    for (final wallet in wallets) {
      if (await intents.walletHeld(wallet.id)) continue;
      await intents.releaseWallet(wallet.id, wallet.network);
    }
    for (final seed in seeds) {
      await intents.releaseSeedIfUnheld(seed);
    }
  }

  Future<Set<String>> _members(String view) async => {
    for (final row in await (_database.select(
      _database.viewMembers,
    )..where((row) => row.viewId.equals(view))).get())
      row.member,
  };

  /// The wallets [view] lists, each with its seed and [view]'s membership.
  Future<List<_Listed>> _listed(String view) async {
    final query = _database.select(_database.walletMembers).join([
      innerJoin(
        _database.wallets,
        _database.wallets.id.equalsExp(_database.walletMembers.walletId),
      ),
    ])..where(_database.walletMembers.viewId.equals(view));
    return [
      for (final row in await query.get())
        (
          id: row.readTable(_database.wallets).id,
          secret: row.readTable(_database.wallets).secretFingerprint,
          network: row.readTable(_database.wallets).network,
          member: row.readTable(_database.walletMembers),
        ),
    ];
  }

  Future<SecretFailure?> _walletRemovalVeto(
    List<_Listed> visible,
    List<_Listed> departing,
    ViewWalletDependencies? dependencies,
  ) async {
    if (departing.any((wallet) => wallet.member.isDefault)) {
      return const SecretInUseFailure();
    }
    if (departing.isEmpty) return null;
    return walletDependencyVeto(
      dependencies,
      {for (final wallet in visible) wallet.id},
      {for (final wallet in departing) wallet.id},
    );
  }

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

typedef _Listed = ({
  String id,
  String? secret,
  String network,
  WalletMember member,
});

final class _NoSuchView implements Exception {
  const _NoSuchView();
}
