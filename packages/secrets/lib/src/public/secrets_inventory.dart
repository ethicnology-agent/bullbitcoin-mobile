import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bip39_mnemonic/bip39_mnemonic.dart';
import 'package:bull_logger/bull_logger.dart';
import 'package:drift/drift.dart' show Value;
import 'package:legacy_storage/coordination.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/src/crypto/crypto.dart';
import 'package:secrets/src/data/data.dart'
    show
        inventorySessionChangedFailure,
        inventoryCredentialRequiredFailure,
        inventoryLockedFailure,
        secretNotInViewFailure,
        incompatibleBip85ArchiveFailure,
        viewNotOpenFailure,
        viewInUseFailure,
        invalidBip85HexLengthFailure,
        metadataBackupTooLargeFailure,
        unreadableBip85RecordFailure;

import '../data/access_repository.dart';
import '../data/ark_notify_policy.dart';
import '../data/backup_guard.dart';
import '../data/boundary.dart' show boundary;
import '../data/deletion_intent_repository.dart';
import '../data/derivation_repository.dart';
import '../data/inventory_import.dart';
import '../data/inventory_repository.dart';
import '../data/inventory_session.dart';
import '../data/inventory_store.dart';
import '../data/ready_inventory_store.dart';
import '../data/system_boot_clock.dart';
import '../domain/boot_clock.dart';
import '../data/view_administration_repository.dart';
export '../data/ready_inventory_store.dart' show inventoryReadinessFailure;
import '../data/secrets_database.drift.dart' show DerivationsCompanion;
import '../data/secrets_database.dart' show SecretsDatabase;
import '../domain/access_attempt.dart';
import '../domain/backup_candidate.dart';
import '../domain/domain.dart';
import '../domain/inventory_backup_verification.dart';
import '../domain/metadata_backup_wallet.dart';
import '../domain/recorded_derivation.dart';
import '../domain/registered_wallet.dart';
import '../domain/wallet_registration.dart';
import 'extensions.dart';
import 'secret.dart';
import 'secrets.dart';
import 'custody_lock.dart';
import 'custody_ports.dart';
import 'seed_reference_port.dart';
import 'wallet_inventory.dart';

part 'active_view_scope.dart';
part 'bip85_derivations.dart';
part 'derivation_signal.dart';
part 'opened_views.dart';
part 'wallet_catalogue_signal.dart';

/// Seeds held by locally signing wallets of every view and by the `secret:`
/// membership of every other view, for the one caller that may ask: the
/// deletion check, which must not delete a seed a hidden view still holds. A watch-only origin never keeps a seed alive (#2634); a locked
/// session, an unreadable inventory or an invalid local reference cannot prove
/// the seed unused.
///
/// This is not on [SecretsInventory], which a view's code holds: that list
/// names the seeds of views the session may not open. It is reachable only
/// through `SeedReferences.forInventory`, as the package's own composition.
@internal
SeedReferencePort custodyReferencesOf(SecretsInventory inventory) =>
    _InventoryCustody(inventory);

final class _InventoryCustody implements SeedReferencePort {
  final SecretsInventory _inventory;

  const _InventoryCustody(this._inventory);

  @override
  Future<Result<Set<Fingerprint>, Failure>> getCustodyFingerprints() async =>
      switch (await _inventory._inSession(
        (_, view) =>
            _inventory._wallets.custodyFingerprints(membershipsBesides: view),
      )) {
        Ok(:final value) => Ok(value),
        Err() => const Err(SeedReferencesUnavailable()),
      };
}

/// The foreground wallet inventory. Access starts with the persisted policy.
/// Lock invalidates any pending read and the next operation checks the session.
final class SecretsInventory implements WalletInventory {
  final InventoryStore _store;
  final AccessRepository _access;
  final InventoryRepository _wallets;
  final DerivationRepository _derivations;
  final BackupGuard _guard;
  final ViewAdministrationRepository _administration;
  final SessionAuthority _authority;
  final ViewWalletDependencies? _viewWalletDependencies;
  late final WalletCatalogueSignal walletCatalogue = WalletCatalogueSignal._(
    _authority,
  );
  late final _derivationsSignal = _DerivationSignal();
  var _session = 0;
  Future<void>? _pendingDrain;

  /// The views opened by the authentications of the live session. Empty while
  /// locked. [_epoch] changes at every lock, so an [OpenedViews] kept across a
  /// lock is refused even after a new unlock.
  var _openedViews = <ViewSummary>[];
  var _epoch = 0;

  SecretsInventory._(
    this._store,
    this._access,
    this._guard,
    this._authority,
    this._viewWalletDependencies,
  ) : _wallets = InventoryRepository(_store.database),
      _administration = ViewAdministrationRepository(
        _store.database,
        _guard,
        _access,
      ),
      _derivations = DerivationRepository(_store.database) {
    _authority.bindMemberships(_seedsOf);
  }

  /// The seeds the token's view holds, however many views the file holds.
  /// An unreadable membership is a failure the caller sees, never a list.
  Future<Result<Set<String>, SecretFailure>> _seedsOf(SessionToken token) =>
      boundary(
        () async => {
          for (final fingerprint in await viewSecrets(
            _store.database,
            token.activeView,
          ))
            fingerprint.hex,
        },
        orElse: FetchSecretFailure.new,
      );

  bool get _unlocked => _authority.current != null;

  /// Open an existing, admitted inventory. A missing receipt blocks publication.
  ///
  /// [backupVerification] is the composition's one verifier, bound here before
  /// the capability exists. Without it the inventory refuses every decision that
  /// needs a backup proof; no operation lets a caller supply its own.
  ///
  /// [authority] is the session shared with `Secrets`. The inventory is the only
  /// writer: an authentication grants a token, locking revokes it.
  ///
  /// [bootClock] measures the time after which failed attempts are forgotten,
  /// one per full hour; the default reads the platform's boot clock.
  @useResult
  static Future<Result<SecretsInventory, DatabaseOpenFailure>> open({
    required File file,
    required RuntimeAdmission admission,
    InventoryBackupVerification? backupVerification,
    required SessionAuthority authority,
    ViewWalletDependencies? viewWalletDependencies,
    BootClock bootClock = const SystemBootClock(),
  }) async {
    final opened = await openReadyInventoryStore(
      file,
      admission,
      foreground: true,
    );
    switch (opened) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        if (await reconcileInventoryAccess(value.database) case Err(
          :final failure,
        )) {
          await value.close();
          return Err(inventoryReadinessFailure(failure));
        }
        final guard = BackupGuard(backupVerification, value.database);
        final access = AccessRepository(value.database, guard, bootClock);
        // Best effort and recoverable: an unrecorded settlement is redone at
        // the next write, so it is a warning with the failure type alone.
        if (await access.settleAtOpen() case Err(:final failure)) {
          log.warning('secrets.access.settle_failed ${failure.runtimeType}');
        }
        switch (await access.protectionAtOpen()) {
          case Err(:final failure):
            await value.close();
            return Err(failure);
          case Ok(value: final protected):
            final inventory = SecretsInventory._(
              value,
              access,
              guard,
              authority,
              viewWalletDependencies,
            );
            if (protected) return Ok(inventory);
            // No view requires a credential: the session starts open.
            switch (await inventory._openWithoutCredential(
              inventory._session,
            )) {
              case Ok():
                return Ok(inventory);
              case Err():
                await inventory.close();
                return const Err(
                  DatabaseFileUnavailable(DatabaseFileProblem.inaccessible),
                );
            }
        }
    }
  }

  @useResult
  Future<Result<bool, SecretFailure>> isProtected() => _access.isProtected();

  @useResult
  Future<Result<AccessAttempt, SecretFailure>> accessStatus() =>
      _access.status();

  /// Whether Ark may notify for [parent] while the app is locked: the rule of
  /// [ArkBackgroundAccess.mayNotify], asked in the foreground so an OS alarm is
  /// scheduled by the same rule there. It reads no seed and is not gated by
  /// the session: it answers a bool about the policy, never about a secret.
  @override
  @useResult
  Future<bool> mayNotifyArk(Fingerprint parent) =>
      arkNotifyPermitted(_store.database, parent);

  /// Whether no session may use secrets right now.
  bool get isLocked => !_unlocked;

  /// True on every lock, false on every unlock, in order.
  Stream<bool> get lockedChanges => _authority.changes.map((t) => t == null);

  /// The view in use, or null while locked.
  ViewId? get activeView {
    final view = _authority.current?.activeView;
    return view == null ? null : ViewId(view);
  }

  /// The views the live session opened, for a host that composes the view
  /// screens. Null while locked: there is no session to administer.
  OpenedViews? get openedViews =>
      _unlocked ? OpenedViews._(this, _epoch) : null;

  /// Presents [candidate] to every credential at once and opens the views it
  /// unlocks. One guess is one attempt, whatever the number of credentials.
  /// The result names the views opened and nothing about the others.
  ///
  /// Authenticating inside a live session adds the views the credential opens
  /// and keeps the view in use and its handles. Only a locked inventory starts
  /// a session, on the first opened view by name.
  @useResult
  Future<Result<ViewAuthentication, SecretFailure>> authenticate(
    String candidate,
  ) async {
    if (_pendingDrain != null) return const Err(inventoryLockedFailure);
    final current = _session;
    final outcome = await _access.authenticate(candidate);
    if (current != _session || _pendingDrain != null) {
      return const Err(inventorySessionChangedFailure);
    }
    switch (outcome) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        if (!value.attempt.accepted) {
          return Ok(ViewAuthentication._(value.attempt, null));
        }
        final wasLocked = !_unlocked;
        // The remembered view is read before anything is published, so a
        // lock that lands meanwhile still wins.
        final chosen = wasLocked ? await _choose(value.opened) : null;
        if (current != _session || _pendingDrain != null) {
          return const Err(inventorySessionChangedFailure);
        }
        if (wasLocked) _epoch++;
        _mergeOpened(value.opened);
        final opened = OpenedViews._(this, _epoch);
        if (chosen != null) await _startSession(chosen);
        return Ok(ViewAuthentication._(value.attempt, opened));
    }
  }

  /// The flow of an installation that shows one view: authenticate, then open
  /// the view the session would start on.
  @useResult
  Future<Result<AccessAttempt, SecretFailure>> unlock(String candidate) async =>
      (await authenticate(candidate)).map((value) => value.attempt);

  void _mergeOpened(List<ViewSummary> add) {
    final byId = {for (final view in _openedViews) view.id: view};
    for (final view in add) {
      byId[view.id] = view;
    }
    _openedViews = List.unmodifiable(byId.values);
  }

  /// The view a session starts on among [opened] (never empty): the one
  /// opened last when this authentication opened it, otherwise the first by
  /// name. The memory is read only here, after an authentication, and a view
  /// this authentication did not open is never chosen.
  Future<ViewSummary> _choose(List<ViewSummary> opened) async {
    final remembered = switch (await _access.lastView()) {
      Ok(:final value) => value,
      // A memory that cannot be read changes which view opens first, nothing
      // else: it is logged, not hidden, and never decides an access.
      Err(:final failure) => () {
        log.warning(
          'secrets.views.last_view_unreadable ${failure.runtimeType}',
        );
        return null;
      }(),
    };
    return opened.firstWhere(
      (view) => view.id.value == remembered,
      orElse: () => opened.first,
    );
  }

  /// Opens the session on [view]: the grant is synchronous, so nothing can
  /// interleave between the checks that precede it and the token.
  Future<void> _startSession(ViewSummary view) async {
    _authority.grant(view.id.value);
    if (await _access.rememberView(view.id.value) case Err(:final failure)) {
      log.warning('secrets.views.last_view_unwritten ${failure.runtimeType}');
    }
  }

  /// [session] is the generation read before anything was awaited: a lock
  /// that lands during the reads bumps it, and the grant below is refused.
  Future<Result<void, SecretFailure>> _openWithoutCredential(
    int session,
  ) async {
    final opened = await _access.openWithoutCredential();
    switch (opened) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: null):
        return const Err(inventoryCredentialRequiredFailure);
      case Ok(:final value?):
        if (_unlocked) return const Ok(null);
        final chosen = await _choose(value);
        if (session != _session || _pendingDrain != null || _unlocked) {
          return const Err(inventorySessionChangedFailure);
        }
        _epoch++;
        _mergeOpened(value);
        await _startSession(chosen);
        return const Ok(null);
    }
  }

  /// Closes the inventory, in this order: the admission and the authority
  /// close first, so nothing new starts and no handle reaches key material;
  /// then work already admitted settles. A write that reaches its commit after
  /// the lock is rolled back; one already committed reports its true result.
  ///
  /// What survives a lock after its commit: a command that returns no value
  /// (a PIN change, a background grant, a wallet registration, removal or
  /// property change, a derivation rename or revocation) reports its true
  /// result, because the durable effect exists whatever the session did. It
  /// never publishes a projection of the old view. The one exception is a BIP85
  /// reservation (`reserveHexDerivation`, `reserveMnemonicDerivation`): it hands
  /// a value back and may be derived next, so after a lock it is refused even
  /// when its row committed; the reservation stays recorded and is never
  /// reused.
  ///
  /// Returns false if admitted work had not settled within [drain]. It then
  /// stays closed: the lock never reopens on a timeout, and the operation still
  /// running reports [inventorySessionChangedFailure] when it ends.
  Future<bool> lock({Duration drain = const Duration(seconds: 2)}) async {
    _session++;
    _epoch++;
    _openedViews = <ViewSummary>[];
    final pending = inventoryWritesSettled();
    _pendingDrain = pending;
    _authority.revoke();
    unawaited(
      pending.then((_) {
        if (identical(_pendingDrain, pending)) _pendingDrain = null;
      }),
    );
    try {
      await pending.timeout(drain);
      return true;
    } on TimeoutException {
      return false;
    }
  }

  /// Waits for confirmed completion of any inventory writes admitted before
  /// locking, including when the bounded lock call already timed out.
  Future<void> waitForDrain() async {
    while (true) {
      final pending = _pendingDrain;
      if (pending == null) return;
      await pending;
    }
  }

  @useResult
  Future<Result<void, SecretFailure>> resumeUnprotected() {
    if (_pendingDrain != null) {
      return Future.value(const Err(inventoryLockedFailure));
    }
    return _inSession(requireUnlocked: false, (session, _) async {
      if (_pendingDrain != null) return const Err(inventoryLockedFailure);
      return _openWithoutCredential(session);
    });
  }

  /// The seeds without a tested backup for the requested protection. The
  /// default follows [setCredential]. Pass false to check only the active view,
  /// or true to preflight the first protection of every view. Empty means the view can be protected;
  /// a view holding only watch-only wallets has no seed to prove (D95) and is
  /// still not backed up. Read only: [setCredential] decides again under the
  /// write lock.
  @useResult
  Future<Result<List<Fingerprint>, SecretFailure>> unbackedSecrets({
    bool? everyView,
  }) => _inSession(
    (_, view) => _access.unbackedSecrets(view, everyView: everyView),
  );

  /// Protect the active view, or replace its PIN, from an authenticated
  /// foreground session. Protecting needs a tested backup of every secret the
  /// view holds, judged by the verifier bound at composition.
  ///
  /// With no PIN anywhere, the first PIN protects every view at once, and its
  /// proof covers the secrets of every view.
  ///
  /// Once a PIN exists, the new PIN is a proposal: refused with
  /// [PinCooldownFailure] during a cooldown, it otherwise spends one attempt
  /// and is compared with every credential. It applies to the active view and
  /// the opened views sharing its PIN, never to a view this session did not
  /// open. A PIN another credential already has joins that credential, and
  /// opens nothing until an unlock with it.
  @useResult
  Future<Result<void, SecretFailure>> setCredential(String candidate) async {
    final result = await _inSession(
      (_, view) => _access.replaceCredential(
        candidate,
        view,
        opened: {for (final opened in _openedViews) opened.id.value},
      ),
      preserveCommittedCommand: true,
    );
    if (result is Ok) await _refreshOpened();
    return result;
  }

  /// Re-reads what the session knows of its opened views after a change of
  /// protection, without opening any other view. A failed read keeps the
  /// previous summaries: the change itself already committed.
  Future<void> _refreshOpened() async {
    final epoch = _epoch;
    final opened = _openedViews;
    if (opened.isEmpty) return;
    final fresh = await _access.summariesOf([for (final v in opened) v.id]);
    if (epoch != _epoch) return;
    if (fresh case Ok(:final value)) {
      final byId = {for (final view in value) view.id: view};
      _openedViews = List.unmodifiable([
        for (final view in _openedViews) byId[view.id] ?? view,
      ]);
    }
  }

  /// Permit background sync to read the active view's descriptors while locked.
  @useResult
  Future<Result<void, SecretFailure>> setBackgroundEnabled(
    bool enabled, {
    SessionToken? session,
  }) => _inSession(
    (_, view) => _writeBackgroundGrant(enabled, view),
    preserveCommittedCommand: true,
    expect: session,
  );

  Future<Result<void, SecretFailure>> _writeBackgroundGrant(
    bool enabled,
    String viewId,
  ) async {
    final epoch = _epoch;
    final result = await _access.setBackgroundEnabled(enabled, viewId);
    if (result is Ok && epoch == _epoch) {
      _openedViews = List.unmodifiable([
        for (final view in _openedViews)
          if (view.id.value == viewId)
            ViewSummary(
              id: view.id,
              name: view.name,
              isProtected: view.isProtected,
              backgroundEnabled: enabled,
            )
          else
            view,
      ]);
    }
    return result;
  }

  @useResult
  Future<Result<List<RegisteredWallet>, SecretFailure>> listWallets() =>
      _inSession((_, view) => _wallets.list(view));

  @override
  @useResult
  Future<Result<List<Fingerprint>, SecretFailure>> referencedFingerprints() =>
      _inSession((_, view) => _wallets.referencedFingerprints(view));

  @useResult
  Future<Result<bool, SecretFailure>> hasWallets() async =>
      (await listWallets()).map((wallets) => wallets.isNotEmpty);

  /// Locally signing Bitcoin wallets and their public recovery evidence.
  @useResult
  Future<Result<List<BitcoinRecoveryWallet>, SecretFailure>>
  recoveryWallets() => _inSession((_, view) => _wallets.recoveryWallets(view));

  @useResult
  Future<Result<List<RegisteredWalletDescriptor>, SecretFailure>>
  listDescriptors() {
    final token = _authority.current;
    return token == null
        ? Future.value(const Err(inventoryLockedFailure))
        : listDescriptorsFor(token);
  }

  /// Descriptors for installation-owned recovery of already committed funds.
  /// This uses the admitted inventory and works independently of a live grant
  /// and of the opt-in for periodic background synchronization.
  @useResult
  Future<Result<List<RegisteredWalletDescriptor>, SecretFailure>>
  listRecoveryDescriptors() => _wallets.descriptors(installationWide: true);

  /// Installation-owned settlement of an already recorded session.
  Future<Result<WalletRegistration, SecretFailure>> readRecoveryWallet(
    String id,
  ) => _wallets.readRecoveryWallet(id);

  /// Installed wallets whose local signing seed may still be needed by settlement.
  Future<Result<Set<String>, SecretFailure>> recoveryWalletIdsForSeed(
    Fingerprint seed,
  ) => _wallets.recoveryWalletIdsForSeed(seed);

  /// Reads the seed's current and historical local wallet networks for physical
  /// deletion. An empty set means no network is recorded or the history is
  /// incomplete, so callers must check every backend.
  @useResult
  Future<Result<Set<NetworkEnv>, SecretFailure>> recoveryNetworksForSeed(
    Fingerprint seed,
  ) => _wallets.recoveryNetworksForSeed(seed);

  /// The destination views for a system write about a stored wallet.
  Future<Result<List<String>, SecretFailure>> systemLabelDestinations(
    String id,
  ) => _wallets.walletHolderIds(id);

  late final ActiveViewScope viewScope = ActiveViewScope._(this);

  /// Read-only access to this inventory's foreground grant.
  ForegroundSession get foregroundSession => _authority.foreground;

  /// Reads descriptors only while [token] is this inventory's live grant.
  @useResult
  Future<Result<List<RegisteredWalletDescriptor>, SecretFailure>>
  listDescriptorsFor(SessionToken token) async {
    final result = await _inSession(
      (_, view) => _wallets.descriptors(foregroundView: view),
      expect: token,
    );
    return _authority.isCurrent(token)
        ? result
        : const Err(inventorySessionChangedFailure);
  }

  @useResult
  Future<Result<RegisteredWallet?, SecretFailure>> findWallet(String id) =>
      _inSession((_, view) => _wallets.find(view, id));

  @override
  @useResult
  Future<Result<WalletRegistration, SecretFailure>> readWallet(String id) =>
      _inSession((_, view) => _wallets.read(view, id));

  /// Publishes a joined read only while the session that started it is live.
  /// Exceptions from [read] propagate to the caller.
  @useResult
  Future<Result<T, SecretFailure>> readInSession<T>(
    Future<T> Function() read,
  ) => _inSession((_, _) async => Ok(await read()));

  @override
  @useResult
  Future<Result<WalletSelection, SecretFailure>> walletsForNetwork(
    Network network,
  ) => _inSession((_, view) => _wallets.listForNetwork(view, network));

  /// Lists [wallet] in this session's view with the properties it carries.
  ///
  /// Reserve the ID before preparing properties owned by other stores. The
  /// callback must not call back into this inventory. If it fails, the wallet
  /// and its membership are not published; a retry prepares its properties.
  /// When passed true, the callback must preserve the backup evidence of a
  /// seed or wallet the installation already holds, in this view or another,
  /// and refuse a conflicting wallet identity.
  ///
  /// A wallet already registered is listed again once its whole identity
  /// matches, with the same outcome whether or not another view lists it;
  /// only one this view already lists is [WalletAlreadyRegisteredFailure]. A
  /// seed this view does not hold is taken only when this session made or
  /// proved its words.
  ///
  /// [session] is the grant the caller checked its view in, required: the
  /// wallet is written only into that session's view. A switch or a lock
  /// since then is refused with the session-changed failure inside the write
  /// transaction, and nothing is written.
  @useResult
  Future<Result<void, SecretFailure>> registerWallet(
    RegisteredWallet wallet, {
    required SessionToken session,
    Future<Result<void, SecretFailure>> Function(bool existingSecretMember)?
    prepareProperties,
  }) => CustodyLock.run(
    () => _withSeedProof(
      wallet,
      session,
      (seedProved) => _inSession(
        (_, view) => _wallets.register(
          wallet,
          view: view,
          guard: _guard,
          seedProved: seedProved,
          prepareProperties: prepareProperties,
          stillCurrent: () => _authority.isCurrent(session),
        ),
        preserveCommittedCommand: true,
        expect: session,
      ),
    ),
  );

  /// Whether [session] may take [wallet]'s seed: its view holds it, or the
  /// session made or proved its words. Read before the write transaction,
  /// which the membership read would otherwise wait on.
  Future<Result<void, SecretFailure>> _withSeedProof(
    RegisteredWallet wallet,
    SessionToken session,
    Future<Result<void, SecretFailure>> Function(bool seedProved) run,
  ) async {
    final seed = Fingerprint.tryParse(wallet.secretFingerprint ?? '');
    // The same rule for one view or many: a seed the view does not hold is
    // proved only by words this session made or read. A reference that names
    // no seed proves nothing.
    var seedProved = false;
    if (seed != null) {
      switch (await _authority.mayUse(session, seed)) {
        case Ok(:final value):
          seedProved = value;
        case Err(:final failure):
          return Err(failure);
      }
    }
    return run(seedProved);
  }

  @useResult
  Future<Result<void, SecretFailure>> setWalletProperties({
    required String id,
    required String? label,
    required DateTime? birthday,
    required bool isDefault,
  }) => _inSession(
    (_, view) => _wallets.updateProperties(
      view: view,
      id: id,
      label: label,
      birthday: birthday,
      isDefault: isDefault,
    ),
    preserveCommittedCommand: true,
  );

  /// Removes a registration when compensating for failed provisioning.
  /// User-requested deletion goes through [deleteWallet].
  /// Removes the wallet from this session's view only, with the same outcome
  /// whether or not another view lists it. Its native store and its seed are
  /// recorded for deletion once nothing holds them, and deleted later by
  /// `SeedReferences.completeDeletions`.
  ///
  /// [session] is the grant the caller checked its view in, required: a
  /// switch since then is refused inside the write transaction and nothing
  /// is removed from the view opened since.
  @useResult
  Future<Result<void, SecretFailure>> removeWallet(
    String id, {
    required SessionToken session,
  }) => _removeWallet(id, session: session, checkDependencies: false);

  /// Removes a wallet from the captured view after checking its default flag
  /// and the ongoing dependencies visible through that view.
  @useResult
  Future<Result<void, SecretFailure>> deleteWallet(
    String id, {
    required SessionToken session,
  }) => _removeWallet(id, session: session, checkDependencies: true);

  Future<Result<void, SecretFailure>> _removeWallet(
    String id, {
    required SessionToken session,
    required bool checkDependencies,
  }) => CustodyLock.run(
    () => _inSession(
      (_, view) => _wallets.remove(
        view: view,
        id: id,
        guard: _guard,
        checkDependencies: checkDependencies,
        dependencies: _viewWalletDependencies,
        stillCurrent: () => _authority.isCurrent(session),
      ),
      preserveCommittedCommand: true,
      expect: session,
    ),
  );

  /// Lets this session's view go of a seed no wallet of it uses, once the
  /// seed's tested backup is verified, whether or not another view holds it.
  /// A wallet of this view still using it is [SecretInUseFailure]. The seed
  /// is recorded for deletion once nothing holds it.
  /// [session] binds it to the view the caller checked, like [removeWallet].
  @useResult
  Future<Result<void, SecretFailure>> releaseSeed(
    Fingerprint seed, {
    required SessionToken session,
  }) => CustodyLock.run(
    () => _inSession(
      (_, view) => _administration.release(
        view: view,
        secret: seed,
        stillCurrent: () => _authority.isCurrent(session),
      ),
      preserveCommittedCommand: true,
      expect: session,
    ),
  );

  /// The recorded deletions, for the custody coordinator alone.
  @internal
  Future<Result<List<PendingDeletion>, SecretFailure>> pendingDeletions() =>
      _inSession(
        (_, _) => boundary(
          () => DeletionIntentRepository(_store.database).pending(),
          orElse: FetchSecretFailure.new,
        ),
      );

  /// Whether the inventory still holds what [intent] would delete: any view's
  /// wallet membership for a wallet, any view's seed membership or local
  /// wallet row for a seed. An unreadable inventory is a failure: neither
  /// held nor free, so the deletion is neither done nor cancelled.
  @internal
  Future<Result<bool, SecretFailure>> stillHeld(PendingDeletion intent) {
    final intents = DeletionIntentRepository(_store.database);
    return _inSession(
      (_, _) => boundary(
        () => intent.kind == seedDeletion
            ? intents.seedHeld(intent.identity)
            : intents.walletHeld(intent.identity),
        orElse: FetchSecretFailure.new,
      ),
    );
  }

  /// The native store of [intent] is deleted: its shared row goes with the
  /// intent, unless a view lists the wallet again.
  @internal
  Future<Result<void, SecretFailure>> finishWalletDeletion(
    PendingDeletion intent,
  ) => _inSession(
    (_, _) => boundary(
      () => DeletionIntentRepository(_store.database).finishWallet(intent),
      orElse: StoreSecretFailure.new,
    ),
  );

  @internal
  Future<Result<void, SecretFailure>> finishSeedDeletion(
    PendingDeletion intent,
  ) => _inSession(
    (_, _) => boundary(
      () => DeletionIntentRepository(_store.database).finishSeed(intent),
      orElse: StoreSecretFailure.new,
    ),
  );

  /// Forgets [intent]: its deletion is confirmed, or a holder came back.
  @internal
  Future<Result<void, SecretFailure>> forgetDeletion(PendingDeletion intent) =>
      _inSession(
        (_, _) => boundary(
          () => DeletionIntentRepository(_store.database).clear(intent),
          orElse: StoreSecretFailure.new,
        ),
      );

  /// Operates on historical BIP85 children in the current foreground view.
  Bip85Derivations bip85(Secrets secrets) => Bip85Derivations._(this, secrets);

  @useResult
  Future<Result<List<RecordedDerivation>, SecretFailure>> listDerivations() =>
      _inSession((_, view) => _derivations.list(view));

  @useResult
  Future<Result<RecordedDerivation, SecretFailure>> reserveHexDerivation({
    required Fingerprint parent,
    required int length,
    String? alias,
  }) => _inSession(
    (_, view) => _derivations.reserveHex(
      view: view,
      parent: parent,
      length: length,
      alias: alias,
    ),
  );

  @useResult
  Future<Result<RecordedDerivation, SecretFailure>> reserveMnemonicDerivation({
    required Fingerprint parent,
    required MnemonicLength length,
    required Language language,
    String? alias,
  }) => _inSession(
    (_, view) => _derivations.reserveMnemonic(
      view: view,
      parent: parent,
      length: length,
      language: language,
      alias: alias,
    ),
  );

  /// Reserves a backup key path for a member of the current view.
  @useResult
  Future<Result<RecordedDerivation, SecretFailure>> reserveBackupDerivation({
    required BackupSession session,
    required Fingerprint parent,
    required bool metadata,
  }) => _inBackupSession(
    session,
    (view) => _derivations.reserveBackup(
      view: view,
      parent: parent,
      metadata: metadata,
    ),
    isWrite: true,
  );

  /// Creates a vault only after committing a reservation for its live member.
  @useResult
  Future<Result<({EncryptedVault vault, VaultKey key}), SecretFailure>>
  createRecoverbullBackup({
    required Secret secret,
    Map<String, dynamic> metadata = const {},
  }) {
    final snapshot = Map<String, dynamic>.unmodifiable(metadata);
    return _createRecoverbullBackup(
      secret: secret,
      seal: (path) => secret.backupRecoverbull(path: path, metadata: snapshot),
    );
  }

  /// Creates a version 2 vault bound to [backupId], [rpId] and [credentialId] after committing the same reservation as [createRecoverbullBackup]. The file keeps the ordinary BIP85 key; the passkey protects only the server copy of that key.
  @useResult
  Future<Result<({EncryptedVault vault, VaultKey key}), SecretFailure>>
  createRecoverbullPasskeyBackup({
    required Secret secret,
    required List<int> backupId,
    required String rpId,
    required List<int> credentialId,
    Map<String, dynamic> metadata = const {},
  }) {
    final snapshot = Map<String, dynamic>.unmodifiable(metadata);
    final id = List<int>.of(backupId);
    final credential = List<int>.of(credentialId);
    return _createRecoverbullBackup(
      secret: secret,
      seal: (path) => secret.backupRecoverbullPasskey(
        path: path,
        backupId: id,
        rpId: rpId,
        credentialId: credential,
        metadata: snapshot,
      ),
    );
  }

  Future<Result<({EncryptedVault vault, VaultKey key}), SecretFailure>>
  _createRecoverbullBackup({
    required Secret secret,
    required Future<
      Result<({EncryptedVault vault, VaultKey key}), SecretFailure>
    >
    Function(String path)
    seal,
  }) {
    return _inSession((session, view) async {
      if (!secretBelongsToSession(secret, _authority)) {
        return const Err(inventorySessionChangedFailure);
      }
      final members = await _access.backupSeedMembers(view);
      if (members case Err(:final failure)) return Err(failure);
      if (!(members as Ok<List<Fingerprint>, SecretFailure>).value.contains(
        secret.id,
      )) {
        return const Err(secretNotInViewFailure);
      }
      final reserved = await _derivations.reserveBackup(
        view: view,
        parent: secret.id,
        metadata: false,
      );
      if (reserved case Err(:final failure)) return Err(failure);
      if (session != _session) return const Err(inventorySessionChangedFailure);
      final sealed = await seal(
        (reserved as Ok<RecordedDerivation, SecretFailure>).value.path,
      );
      if (sealed case Err(:final failure)) return Err(failure);
      final current = await _access.backupSeedMembers(view);
      if (current case Err(:final failure)) return Err(failure);
      if (!(current as Ok<List<Fingerprint>, SecretFailure>).value.contains(
        secret.id,
      )) {
        return const Err(secretNotInViewFailure);
      }
      return sealed;
    });
  }

  @useResult
  Future<Result<void, SecretFailure>> renameDerivation(
    RecordedDerivation derivation,
    String? alias,
  ) => _updateDerivation(derivation, DerivationsCompanion(alias: Value(alias)));

  @useResult
  Future<Result<void, SecretFailure>> setDerivationActive(
    RecordedDerivation derivation, {
    required bool active,
  }) => _updateDerivation(
    derivation,
    DerivationsCompanion(status: Value(active ? 'active' : 'revoked')),
  );

  Future<Result<void, SecretFailure>> _updateDerivation(
    RecordedDerivation derivation,
    DerivationsCompanion change,
  ) => _inSession(
    (_, view) => _derivations.update(
      view: view,
      parentFingerprint: derivation.parentFingerprint,
      path: derivation.path,
      change: change,
    ),
    preserveCommittedCommand: true,
  );

  /// Runs [run] in the session now live, for the view that session opened. The
  /// view comes from the token, never from the caller: a view id supplied by a
  /// caller is not a right (D96).
  Future<Result<T, SecretFailure>> _inSession<T>(
    Future<Result<T, SecretFailure>> Function(int session, String view) run, {
    bool requireUnlocked = true,
    bool preserveCommittedCommand = false,
    SessionToken? expect,
  }) async {
    final token = _authority.current;
    if (requireUnlocked && token == null) {
      return const Err(inventoryLockedFailure);
    }
    // A capability taken in an earlier generation names a session that is
    // over, whoever holds the current one now.
    if (expect != null && !_authority.isCurrent(expect)) {
      return const Err(inventorySessionChangedFailure);
    }
    final session = _session;
    final view = token?.activeView ?? defaultViewId;
    return runInventorySession(
      () => run(session, view),
      isCurrent: () => session == _session,
      preserveCommittedCommand: preserveCommittedCommand,
      onCatalogueCommit: walletCatalogue._committed,
      onDerivationsCommit: _derivationsSignal._committed,
    );
  }

  /// Simulates a missing policy row and invalidates its active Drift reads.
  @visibleForTesting
  Future<void> removeAccessStateForTesting() async {
    final database = _store.database;
    await database.delete(database.accessState).go();
  }

  /// Test seam: registers [wallet] the way an import that read its seed's
  /// words in this session does, so a test needs no real mnemonic for a seed
  /// it only names. A reference that names no seed is still refused.
  @visibleForTesting
  Future<Result<void, SecretFailure>> registerProvedWalletForTesting(
    RegisteredWallet wallet, {
    Future<Result<void, SecretFailure>> Function(bool existingSecretMember)?
    prepareProperties,
  }) {
    final token = _authority.current;
    if (token == null) return Future.value(const Err(inventoryLockedFailure));
    final seed = Fingerprint.tryParse(wallet.secretFingerprint ?? '');
    if (seed != null) _authority.noteMade(token, seed);
    return registerWallet(
      wallet,
      session: token,
      prepareProperties: prepareProperties,
    );
  }

  /// Test seam: a wallet row visible to [view] only, as a second view would
  /// hold one. No public operation can create a view yet.
  @visibleForTesting
  Future<void> insertWalletInViewForTesting({
    required String view,
    required RegisteredWallet wallet,
  }) async {
    final database = _store.database;
    await database.customStatement(
      'INSERT OR IGNORE INTO views (id, name, background_enabled) VALUES (?, ?, 1)',
      [view, view],
    );
    await database.customStatement(
      '''INSERT INTO wallets (id, secret_fingerprint, master_fingerprint, signer,
         network, xpub, external_descriptor, internal_descriptor, label, birthday,
         is_default) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)''',
      [
        wallet.id,
        wallet.secretFingerprint,
        wallet.masterFingerprint,
        wallet.signer,
        wallet.network,
        wallet.xpub,
        wallet.externalDescriptor,
        wallet.internalDescriptor,
        wallet.label,
        wallet.birthday,
        wallet.isDefault ? 1 : 0,
      ],
    );
    final secret = wallet.secretFingerprint;
    if (secret != null) {
      await database.customStatement(
        'INSERT OR IGNORE INTO view_members (view_id, member) VALUES (?, ?)',
        [view, 'secret:$secret'],
      );
    }
    await database.customStatement(
      'INSERT INTO wallet_members (view_id, wallet_id, label, birthday, '
      'is_default) VALUES (?, ?, ?, ?, ?)',
      [
        view,
        wallet.id,
        wallet.label,
        wallet.birthday,
        wallet.isDefault ? 1 : 0,
      ],
    );
  }

  /// Test seam: makes an existing wallet visible to [view] too.
  @visibleForTesting
  Future<void> shareWalletWithViewForTesting({
    required String view,
    required String walletId,
  }) async {
    final database = _store.database;
    await database.customStatement(
      'INSERT OR IGNORE INTO views (id, name, background_enabled) VALUES (?, ?, 1)',
      [view, view],
    );
    await database.customStatement(
      'INSERT INTO wallet_members (view_id, wallet_id, label, birthday, '
      'is_default) SELECT ?, id, label, birthday, is_default FROM wallets '
      'WHERE id = ?',
      [view, walletId],
    );
  }

  Future<void> close() async {
    await lock();
    await walletCatalogue._close();
    await _derivationsSignal._close();
    await _store.close();
  }
}

/// The metadata backup client cannot fetch raw descriptors from this view.
extension MetadataBackupInventory on SecretsInventory {
  @useResult
  Future<Result<List<MetadataBackupWallet>, SecretFailure>>
  metadataBackupWallets(Secrets secrets) => _inSession((_, view) async {
    final projection = await _wallets.metadataBackupWallets(view);
    if (projection case Err(:final failure)) return Err(failure);
    final wallets =
        (projection as Ok<List<MetadataBackupWallet>, SecretFailure>).value;
    final available = <Fingerprint, bool>{};
    final verified = <MetadataBackupWallet>[];
    for (final wallet in wallets) {
      final reference = wallet.secret;
      if (reference == null) {
        verified.add(wallet);
        continue;
      }
      var present = available[reference];
      if (present == null) {
        switch (await secrets.fetch(reference)) {
          case Ok():
            present = true;
          case Err(failure: SecretNotFoundFailure()):
            present = false;
          case Err(:final failure):
            return Err(failure);
        }
        available[reference] = present;
      }
      verified.add(present ? wallet : MetadataBackupWallet(id: wallet.id));
    }
    return Ok(List.unmodifiable(verified));
  });
}

/// One live session as a backup client sees it: the durable view it reads and
/// whether the authority still holds the exact generation it was issued in.
///
/// A lock revokes it for good: reopening the same view later is a new
/// generation, so an operation started before the lock can never continue
/// after it. [view] is only an identity to partition state by; it grants
/// nothing.
final class BackupSession {
  /// The durable identifier of the view; stable across sessions.
  final String view;
  final SecretsInventory _inventory;
  final int _generation;

  BackupSession._(this.view, this._inventory, this._generation);

  /// False as soon as the session ended, including when the view was reopened.
  bool get isCurrent =>
      _inventory._unlocked && _inventory._session == _generation;
}

/// Authenticated metadata bytes and the seed that authenticated them.
final class OpenedMetadataBackup {
  final Uint8List plaintext;
  final Fingerprint fingerprint;

  const OpenedMetadataBackup({
    required this.plaintext,
    required this.fingerprint,
  });
}

/// Opened files and whether unavailable seeds left any file unresolved.
final class MetadataBackupOpenResult {
  final List<OpenedMetadataBackup?> entries;
  final bool incomplete;

  const MetadataBackupOpenResult({
    required this.entries,
    required this.incomplete,
  });
}

/// Metadata backup operations bound to a live view. Encryption reads a
/// view-member seed inside Secrets; neither seeds nor derived keys leave it.
/// Every operation refuses a [BackupSession] that is no longer current.
extension MetadataBackupRestore on SecretsInventory {
  /// The live session. Backup state is partitioned by its [BackupSession.view]
  /// and every effect re-checks [BackupSession.isCurrent] immediately before
  /// it starts.
  @useResult
  Future<Result<BackupSession, SecretFailure>> backupSession() => _inSession(
    (generation, view) async => Ok(BackupSession._(view, this, generation)),
  );

  /// The Bitcoin wallets of [network] visible in this session's view, each with
  /// a verdict of exclusivity decided by Secrets from the real memberships and
  /// the descriptor public keys (see `InventoryRepository.backupCandidates`).
  /// Nothing of another view is ever returned.
  @useResult
  Future<Result<List<BackupCandidate>, SecretFailure>> backupCandidates(
    BackupSession session,
    BitcoinNetwork network,
  ) => _inBackupSession(
    session,
    (view) => _wallets.backupCandidates(view, network),
  );

  /// Encrypts once for a seed held by this exact live view, under the
  /// [reservation] the caller serialized in [plaintext].
  ///
  /// The reservation must be a `backup_data` child this inventory recorded for
  /// [fingerprint] in this view: an envelope is never sealed under a path the
  /// caller made up, so the file's own path is always one its registry names.
  /// Nothing is read from the keystore when the reservation is refused.
  @useResult
  Future<Result<Uint8List, SecretFailure>> sealMetadataBackup({
    required BackupSession session,
    required Secrets secrets,
    required Fingerprint fingerprint,
    required RecordedDerivation reservation,
    required Uint8List plaintext,
  }) {
    // Reserve the longest canonical path, the JSON framing, nonce and tag.
    // Every accepted plaintext can therefore produce an envelope under 4 MiB.
    const maxPlaintextBytes = ((4 * 1024 * 1024 - 59) ~/ 4) * 3 - 28;
    final snapshot = plaintext.length <= maxPlaintextBytes
        ? Uint8List.fromList(plaintext)
        : null;
    return _inBackupSession(session, (view) async {
      if (snapshot == null) return const Err(metadataBackupTooLargeFailure);
      final members = await _access.backupSeedMembers(view);
      if (members case Err(:final failure)) return Err(failure);
      if (!(members as Ok<List<Fingerprint>, SecretFailure>).value.contains(
        fingerprint,
      )) {
        return const Err(secretNotInViewFailure);
      }
      if (!session.isCurrent) return const Err(inventorySessionChangedFailure);
      if (reservation.application != 'backup_data') {
        return const Err(incompatibleBip85ArchiveFailure);
      }
      final recorded = await _derivations.backupReservation(
        view: view,
        parent: fingerprint,
        path: reservation.path,
      );
      if (recorded case Err(:final failure)) return Err(failure);
      if (!session.isCurrent) return const Err(inventorySessionChangedFailure);
      final path =
          (recorded as Ok<RecordedDerivation, SecretFailure>).value.path;
      final sealed = await secrets.sealMetadataBackupInternal(
        fingerprint,
        snapshot,
        path,
      );
      if (sealed case Err(:final failure)) return Err(failure);
      final current = await _access.backupSeedMembers(view);
      if (current case Err(:final failure)) return Err(failure);
      if (!(current as Ok<List<Fingerprint>, SecretFailure>).value.contains(
        fingerprint,
      )) {
        return const Err(secretNotInViewFailure);
      }
      return sealed;
    });
  }

  /// Opens a batch, reading each eligible seed at most once. Invalid or
  /// unauthenticated files have a null entry. All envelopes are parsed before
  /// the first keystore read; omitted [candidates] means all view members.
  @useResult
  Future<Result<MetadataBackupOpenResult, SecretFailure>> openMetadataBackups({
    required BackupSession session,
    required Secrets secrets,
    required List<Uint8List> envelopes,
    Set<Fingerprint>? candidates,
  }) {
    const crypto = MetadataBackupCrypto();
    final parsed = [
      for (final bytes in envelopes)
        bytes.length <= 4 * 1024 * 1024
            ? crypto.parse(Uint8List.fromList(bytes))
            : null,
    ];
    final selected = candidates?.toSet();
    return _inBackupSession(session, (view) async {
      final results = List<OpenedMetadataBackup?>.filled(parsed.length, null);
      if (parsed.every((envelope) => envelope == null)) {
        return Ok(
          MetadataBackupOpenResult(entries: results, incomplete: false),
        );
      }
      var unavailable = false;
      final members = await _access.backupSeedMembers(view);
      if (members case Err(:final failure)) return Err(failure);
      final fingerprints = (members as Ok<List<Fingerprint>, SecretFailure>)
          .value
          .where((id) => selected == null || selected.contains(id))
          .toSet();
      for (final fingerprint in fingerprints) {
        if (List.generate(
          parsed.length,
          (i) => parsed[i] == null || results[i] != null,
        ).every((done) => done)) {
          break;
        }
        if (!session.isCurrent) {
          return const Err(inventorySessionChangedFailure);
        }
        final current = await _access.backupSeedMembers(view);
        if (current case Err(:final failure)) return Err(failure);
        if (!(current as Ok<List<Fingerprint>, SecretFailure>).value.contains(
          fingerprint,
        )) {
          continue;
        }
        final opened = await secrets.openMetadataBackupsInternal(fingerprint, [
          for (var i = 0; i < parsed.length; i++)
            results[i] == null ? parsed[i] : null,
        ]);
        if (opened case Err(:final failure)) {
          if (!session.isCurrent) {
            return const Err(inventorySessionChangedFailure);
          }
          if (failure is FetchSecretFailure ||
              failure is SecretNotFoundFailure) {
            unavailable = true;
            continue;
          }
          return Err(failure);
        }
        final values = (opened as Ok<List<Uint8List?>, SecretFailure>).value;
        for (var i = 0; i < values.length; i++) {
          final value = values[i];
          if (value != null) {
            results[i] = OpenedMetadataBackup(
              plaintext: value,
              fingerprint: fingerprint,
            );
          }
        }
      }
      final current = await _access.backupSeedMembers(view);
      if (current case Err(:final failure)) return Err(failure);
      final eligible = (current as Ok<List<Fingerprint>, SecretFailure>).value;
      for (final result in results) {
        if (result != null && !eligible.contains(result.fingerprint)) {
          return const Err(secretNotInViewFailure);
        }
      }
      return Ok(
        MetadataBackupOpenResult(
          entries: List.unmodifiable(results),
          incomplete:
              unavailable &&
              [
                for (var i = 0; i < parsed.length; i++)
                  if (parsed[i] != null && results[i] == null) i,
              ].isNotEmpty,
        ),
      );
    });
  }

  /// The visible wallet whose network and two public descriptors equal the
  /// given ones. Never matched by identifier.
  @useResult
  Future<Result<String, SecretFailure>> matchPublicWallet({
    required BackupSession session,
    required BitcoinNetwork network,
    required String external,
    required String internal,
  }) => _inBackupSession(
    session,
    (view) => _wallets.matchPublicWallet(
      view: view,
      network: network,
      external: external,
      internal: internal,
    ),
  );

  /// Attaches a label and a birthday to the matching public wallet, only
  /// where the wallet has none. Signer, device and default flag are untouched.
  @useResult
  Future<Result<({bool label, bool birthday}), SecretFailure>>
  restorePublicWalletProperties({
    required BackupSession session,
    required BitcoinNetwork network,
    required String external,
    required String internal,
    required String? label,
    required DateTime? birthday,
  }) => _inBackupSession(
    session,
    (view) => _wallets.restorePublicProperties(
      view: view,
      network: network,
      external: external,
      internal: internal,
      label: label,
      birthday: birthday,
    ),
    isWrite: true,
  );

  /// Merges archived BIP85 records of one parent. All or nothing; it can
  /// add rows and make a child more restricted, never fewer, so the next
  /// index can only rise. It does not lift any recovery block and never
  /// authorizes a new child.
  @useResult
  Future<Result<DerivationMergeReport, SecretFailure>> mergeDerivationArchive({
    required BackupSession session,
    required Fingerprint parent,
    required List<RecordedDerivation> records,
  }) => _inBackupSession(
    session,
    (view) => _derivations.merge(view: view, parent: parent, records: records),
    isWrite: true,
  );

  Future<Result<T, SecretFailure>> _inBackupSession<T>(
    BackupSession session,
    Future<Result<T, SecretFailure>> Function(String view) run, {
    bool isWrite = false,
  }) async {
    if (!identical(session._inventory, this) || !session.isCurrent) {
      return const Err(inventorySessionChangedFailure);
    }
    // A write whose transaction committed before the lock reports what
    // happened: hiding a committed change behind a failure would let the
    // caller retry or journal the wrong state.
    return _inSession(
      (_, _) => run(session.view),
      preserveCommittedCommand: isWrite,
    );
  }
}

/// Scope for background sync. Only descriptors in views with an active
/// background grant can leave this capability. It cannot read seeds or PINs.
final class BackgroundWalletDescriptors {
  final InventoryStore _store;
  final InventoryRepository _wallets;

  BackgroundWalletDescriptors._(this._store)
    : _wallets = InventoryRepository(_store.database);

  @useResult
  static Future<Result<BackgroundWalletDescriptors, DatabaseOpenFailure>> open({
    required File file,
    required RuntimeAdmission admission,
  }) async => (await openReadyInventoryStore(
    file,
    admission,
  )).map(BackgroundWalletDescriptors._);

  @useResult
  Future<Result<List<RegisteredWalletDescriptor>, SecretFailure>> list() =>
      _wallets.descriptors();

  /// Persisted notification policy, read without opening a foreground session.
  Future<Result<bool, SecretFailure>> mirageActive() =>
      _readMirageActive(_store.database);

  Future<void> close() => _store.close();
}
