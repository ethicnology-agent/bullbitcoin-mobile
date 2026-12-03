import 'package:bull_logger/bull_logger.dart';
import 'package:primitives/primitives.dart';

import '../data/deletion_intent_repository.dart';
import '../domain/failures.dart';
import '../domain/inventory_backup_verification.dart';
import '../domain/session_authority.dart' show SessionToken;
import 'custody_lock.dart';
import 'custody_ports.dart';
import 'parent_custody_admission.dart';
import 'secrets.dart';
import 'secrets_inventory.dart' show SecretsInventory, custodyReferencesOf;
import 'seed_reference_port.dart';

/// The foreground custody coordinator: every physical deletion of a seed or a
/// native wallet store goes through it, one at a time under [CustodyLock].
///
/// A view never deletes anything itself. Removing a wallet, letting a seed go
/// or deleting a view records, in the transaction that removes the last
/// holder, the deletion of what nothing holds any more. [completeDeletions]
/// carries those out once every installation-wide holder and dependency is
/// gone, and keeps them otherwise; it is retried on every foreground unlock,
/// and a crash at any point leaves either the data or the intent to finish.
class SeedReferences {
  final List<SeedReferencePort> _owners;
  final ParentCustodyAdmissionPort admission;
  final InventoryBackupVerification _backups;
  final SecretsInventory? _inventory;
  final NativeStoreRelease? _nativeStores;
  final CustodyDependencies _dependencies;
  final List<ReleasedWalletCleanup> _cleanups = [];

  SeedReferences(
    SeedReferencePort walletCatalog, {
    required this.admission,
    required InventoryBackupVerification backupVerification,
    this._nativeStores,
    this._dependencies = const UnwiredCustodyDependencies(),
  }) : _owners = [walletCatalog],
       _backups = backupVerification,
       _inventory = null;

  /// The deletion check over the wallet inventory of every view. The
  /// inventory is not itself a [SeedReferencePort]: its own list is scoped to
  /// the view in use, and this one is not.
  SeedReferences.forInventory(
    SecretsInventory inventory, {
    required this.admission,
    required InventoryBackupVerification backupVerification,
    this._nativeStores,
    this._dependencies = const UnwiredCustodyDependencies(),
  }) : _owners = [custodyReferencesOf(inventory)],
       _backups = backupVerification,
       _inventory = inventory;

  /// Register other custody owners in the composition root before deletion is available.
  void register(SeedReferencePort owner) => _owners.add(owner);

  /// Register a record that decorates a wallet and goes with its native store.
  void registerCleanup(ReleasedWalletCleanup cleanup) => _cleanups.add(cleanup);

  /// Lets the view in use go of [seed], then completes what is recorded.
  ///
  /// Refused only for what this view can see: a wallet of it still using the
  /// seed ([ParentCustodyReferencedFailure]), a missing or unreadable tested
  /// backup. Whether another view holds the seed never changes the outcome;
  /// the seed is deleted only once nothing holds it.
  ///
  /// [session] is the grant the caller checked its view in.
  Future<Result<void, ParentCustodyFailure>> releaseSeed(
    Secrets secrets,
    Fingerprint seed, {
    required SessionToken session,
  }) async {
    final inventory = _inventory;
    if (inventory == null) return const Err(ParentCustodyInventoryFailure());
    switch (await inventory.releaseSeed(seed, session: session)) {
      case Ok():
        break;
      case Err(failure: SecretInUseFailure()):
        return const Err(ParentCustodyReferencedFailure());
      case Err(failure: BackupRequiredFailure()):
        return const Err(ParentCustodyBackupRequiredFailure());
      case Err(
        failure: BackupStateUnavailableFailure() ||
            BackupVerifierUnboundFailure(),
      ):
        return const Err(ParentCustodyBackupUnavailableFailure());
      case Err():
        return const Err(ParentCustodyInventoryFailure());
    }
    // The outcome is the release: what nothing holds goes later if it cannot
    // go now, and the user sees the same either way.
    final _ = await completeDeletions(secrets);
    return const Ok(null);
  }

  /// Carries out every recorded deletion whose holders and dependencies are
  /// all gone, and keeps the others for a later call. Cancels a deletion
  /// whose holder came back. A seed goes only under its parent custody
  /// admission, after every owner's references and its tested backup are
  /// read again there; a native store goes only under its writer lock, after
  /// the inventory is read again there. Absence counts as done only when
  /// proven. Fails only when the recorded deletions cannot be read.
  Future<Result<void, Failure>> completeDeletions(Secrets secrets) =>
      CustodyLock.run(() async {
        final inventory = _inventory;
        if (inventory == null) return const Ok(null);
        final List<PendingDeletion> pending;
        switch (await inventory.pendingDeletions()) {
          case Ok(:final value):
            pending = value;
          case Err(:final failure):
            return Err(failure);
        }
        for (final intent in pending) {
          if (intent.kind == walletNativeDeletion) {
            await _completeWallet(inventory, intent);
          } else if (intent.kind == seedDeletion) {
            final parent = Fingerprint.tryParse(intent.identity);
            if (parent == null) continue;
            final outcome = await _completeSeed(
              inventory,
              secrets,
              parent,
              intent,
            );
            if (outcome case Err(:final failure)) {
              log.fine('Seed deletion kept reason=${failure.runtimeType}');
            }
          }
        }
        return const Ok(null);
      });

  Future<void> _completeWallet(
    SecretsInventory inventory,
    PendingDeletion intent,
  ) async {
    switch (await inventory.stillHeld(intent)) {
      case Ok(value: true):
        // A holder came back: nothing to delete any more.
        final _ = await inventory.forgetDeletion(intent);
        return;
      case Err():
        // Unknown: kept for the next completion.
        return;
      case Ok():
    }
    final network = tryNetworkFromPersistenceCode(intent.network);
    if (network == null ||
        await _dependencies.wallet(intent.identity, network.env) !=
            CustodyHold.none) {
      return;
    }
    final stores = _nativeStores;
    if (stores == null) return;
    final released = await stores.release(
      intent.identity,
      intent.network,
      // Asked again under the store's writer lock: the memberships and every
      // feature's dependencies, any of which may have come back meanwhile.
      stillReleased: () async =>
          switch (await inventory.stillHeld(intent)) {
            Ok(value: false) => true,
            _ => false,
          } &&
          await _dependencies.wallet(intent.identity, network.env) ==
              CustodyHold.none,
    );
    if (released is! Ok) {
      log.fine('Wallet store deletion kept reason=native');
      return;
    }
    // The row goes last: until here it kept what a resume needs.
    if (await inventory.finishWalletDeletion(intent) case Err()) {
      log.warning('Wallet row cleanup deferred reason=storage');
      return;
    }
    for (final cleanup in List.of(_cleanups)) {
      if (await cleanup.walletReleased(intent.identity) case Err()) {
        log.warning('Released wallet cleanup failed reason=unavailable');
      }
    }
    log.fine('Wallet store deleted source=custody');
  }

  /// Resumes exactly this recorded deletion, whatever the parent custody
  /// state an interruption left: `deleting` or `deleted` is a step of this
  /// deletion, never a generic tombstone to replay.
  Future<Result<void, ParentCustodyFailure>> _completeSeed(
    SecretsInventory inventory,
    Secrets secrets,
    Fingerprint parent,
    PendingDeletion intent,
  ) => admission.runExclusive(parent, (lease) async {
    switch (await inventory.stillHeld(intent)) {
      case Ok(value: true):
        final _ = await inventory.forgetDeletion(intent);
        return const Ok(null);
      case Err():
        return const Err(ParentCustodyInventoryFailure());
      case Ok():
    }
    switch (await _custody()) {
      case Ok(:final value) when value.contains(parent):
        return const Err(ParentCustodyReferencedFailure());
      case Err():
        return const Err(ParentCustodyInventoryFailure());
      case Ok():
    }
    if (await _dependencies.seed(parent) != CustodyHold.none) {
      return const Err(ParentCustodyReferencedFailure());
    }
    final ParentCustodyState state;
    switch (lease.readState()) {
      case Ok(:final value):
        state = value;
      case Err(:final failure):
        return Err(failure);
    }
    final bool present;
    switch (await secrets.custodyPresent(parent)) {
      case Ok(:final value):
        present = value;
      case Err():
        return const Err(ParentCustodyDeletionFailure());
    }
    if (!present) {
      // Proven absent: finish the states this deletion left, then forget it.
      if (state == ParentCustodyState.ready) {
        if (lease.markDeleting() case Err(:final failure)) return Err(failure);
      }
      if (state != ParentCustodyState.deleted) {
        if (lease.markDeleted() case Err(:final failure)) return Err(failure);
      }
      return _finishSeed(inventory, intent);
    }
    if (state == ParentCustodyState.deleted) {
      // Words are back under a completed tombstone: this deletion starts
      // over from ready, with its checks below.
      if (lease.reconcilePresent() case Err(:final failure)) {
        return Err(failure);
      }
    }
    switch (await _backups.verify(parent)) {
      case Ok(value: BackupProof.verified):
        break;
      case Ok(value: BackupProof.missing):
        return const Err(ParentCustodyBackupRequiredFailure());
      case Err():
        return const Err(ParentCustodyBackupUnavailableFailure());
    }
    if (state != ParentCustodyState.deleting) {
      if (lease.markDeleting() case Err(:final failure)) return Err(failure);
    }
    if (await secrets.custodyTrash(parent) case Err()) {
      return const Err(ParentCustodyDeletionFailure());
    }
    if (lease.markDeleted() case Err()) {
      return const Err(ParentCustodyDeletionFailure());
    }
    log.fine('Seed deleted source=custody');
    return _finishSeed(inventory, intent);
  });

  static Future<Result<void, ParentCustodyFailure>> _finishSeed(
    SecretsInventory inventory,
    PendingDeletion intent,
  ) async => switch (await inventory.finishSeedDeletion(intent)) {
    Ok() => const Ok(null),
    Err() => const Err(ParentCustodyDeletionFailure()),
  };

  /// Holds admission from complete inventory through trash and durable outcome.
  /// A failed final state write may follow a successful trash: failure does not
  /// prove that the secret is still present. Preserve the tombstone.
  Future<Result<void, ParentCustodyFailure>> deleteUnreferenced(
    Secrets secrets,
    Fingerprint parent, {
    bool reconcileBeforeDelete = false,
  }) => CustodyLock.run(
    () => admission.runExclusive(parent, (lease) async {
      final ParentCustodyState state;
      switch (lease.readState()) {
        case Ok(:final value):
          state = value;
        case Err(:final failure):
          return Err(failure);
      }
      if (state != ParentCustodyState.ready && !reconcileBeforeDelete) {
        return const Err(ParentCustodyStateFailure());
      }
      switch (await _custody()) {
        case Ok(:final value) when value.contains(parent):
          return const Err(ParentCustodyReferencedFailure());
        case Err():
          return const Err(ParentCustodyInventoryFailure());
        case Ok():
      }
      // A new deliberate manual deletion is also a foreground recovery request.
      // Orphan cleanup must never silently retry a prior interrupted deletion.
      if (state != ParentCustodyState.ready) {
        switch (await secrets.fetch(parent)) {
          case Err(failure: SecretNotFoundFailure()):
            return state == ParentCustodyState.deleting
                ? lease.markDeleted()
                : const Ok(null);
          case Err():
            return const Err(ParentCustodyDeletionFailure());
          case Ok():
            if (lease.reconcilePresent() case Err(:final failure)) {
              return Err(failure);
            }
        }
      }
      // A seed is forgotten only once the backup owner proves it can be restored.
      // Judged after the reference checks and the reconciliation above, so a
      // referenced seed refuses first and a parent already gone is never asked
      // for a backup it cannot have, and before the tombstone, so a refusal
      // changes no durable state.
      switch (await _backups.verify(parent)) {
        case Ok(value: BackupProof.verified):
          break;
        case Ok(value: BackupProof.missing):
          return const Err(ParentCustodyBackupRequiredFailure());
        case Err():
          return const Err(ParentCustodyBackupUnavailableFailure());
      }
      if (lease.markDeleting() case Err(:final failure)) return Err(failure);
      if (await secrets.trash(parent) case Err()) {
        return const Err(ParentCustodyDeletionFailure());
      }
      if (lease.markDeleted() case Err()) {
        return const Err(ParentCustodyDeletionFailure());
      }
      return const Ok(null);
    }),
  );

  /// Whether any owner still refers to [seed]. The decision is the only thing
  /// published: the list behind it names the seeds of views the caller may not
  /// open, and an unreadable reference is never an answer of "no".
  Future<Result<bool, Failure>> isReferenced(Fingerprint seed) async =>
      (await _custody()).map((all) => all.contains(seed));

  Future<Result<Set<Fingerprint>, Failure>> _custody() async {
    final fingerprints = <Fingerprint>{};
    try {
      for (final owner in List<SeedReferencePort>.of(_owners)) {
        switch (await owner.getCustodyFingerprints()) {
          case Ok(:final value):
            fingerprints.addAll(value);
          case Err():
            return const Err(SeedReferencesUnavailable());
        }
      }
      return Ok(fingerprints);
    } on Exception {
      return const Err(SeedReferencesUnavailable());
    }
  }
}
