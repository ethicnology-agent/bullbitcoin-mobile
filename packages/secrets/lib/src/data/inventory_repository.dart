import 'package:bip32_keys/bip32_keys.dart';
import 'package:convert/convert.dart' show hex;
import 'package:meta/meta.dart';
import 'package:drift/drift.dart';
import 'package:primitives/primitives.dart';

import '../domain/backup_candidate.dart';
import '../domain/domain.dart';
import '../domain/metadata_backup_wallet.dart';
import '../domain/registered_wallet.dart';
import '../domain/wallet_registration.dart';
import '../public/custody_ports.dart';
import 'backup_guard.dart';
import 'boundary.dart';
import 'deletion_intent_repository.dart';
import 'secrets_database.dart';
import 'secrets_database.drift.dart';
import 'wallet_dependency_veto.dart';
import 'wallet_registration_mapper.dart';

final class InventoryRepository {
  final SecretsDatabase _database;

  @internal
  const InventoryRepository(this._database);

  Future<Result<List<RegisteredWallet>, SecretFailure>> list(String view) =>
      boundary(() async {
        final rows = await _listRows(view);
        return List.unmodifiable(rows.map((row) => _decode(row.data)));
      }, orElse: FetchSecretFailure.new);

  Future<Result<List<MetadataBackupWallet>, SecretFailure>>
  metadataBackupWallets(String view) => boundary(() async {
    final rows = await _listRows(view);
    return List.unmodifiable([
      for (final row in rows) _metadataBackupWallet(row),
    ]);
  }, orElse: FetchSecretFailure.new);

  MetadataBackupWallet _metadataBackupWallet(QueryRow row) {
    final id = row.read<String>('id');
    final registration = decodeWalletRegistration(row.data);
    if (registration == null) return MetadataBackupWallet(id: id);
    final secret = registration.secretFingerprint;
    final watchOnly = registration.signer != WalletSigner.local;
    // A signing wallet needs its seed reference; a watch-only one has none.
    if (secret == null && !watchOnly) return MetadataBackupWallet(id: id);
    final network = registration.network;
    if (watchOnly && network is! BitcoinNetwork) {
      return MetadataBackupWallet(id: id);
    }
    final descriptors = <String>[];
    if (network is BitcoinNetwork) {
      final external = row.read<String>('external_descriptor');
      final internal = row.read<String>('internal_descriptor');
      if (!isPublicBitcoinBackupDescriptor(external) ||
          !isPublicBitcoinBackupDescriptor(internal)) {
        return MetadataBackupWallet(id: id);
      }
      descriptors.addAll([external, internal]);
    }
    return MetadataBackupWallet(
      id: id,
      network: network,
      secret: secret,
      label: registration.label,
      isDefault: registration.isDefault,
      isWatchOnly: watchOnly,
      scriptType: registration.scriptType,
      birthday: registration.birthday,
      bitcoinPublicDescriptors: descriptors,
    );
  }

  /// The one visible Bitcoin wallet whose network and both public descriptors
  /// equal the given ones, ignoring descriptor checksums. An identifier is
  /// never a match: only the public material is. No match is
  /// [WalletRegistrationNotFoundFailure]; several are [UnreadableWalletFailure].
  Future<Result<String, SecretFailure>> matchPublicWallet({
    required String view,
    required BitcoinNetwork network,
    required String external,
    required String internal,
  }) async {
    final matched = await boundary(
      () async => _matches(
        await _listRows(view, networkCode: storedWalletNetwork(network)),
        external,
        internal,
      ).map((row) => row.read<String>('id')).toList(),
      orElse: FetchSecretFailure.new,
    );
    return switch (matched) {
      Ok(value: [final id]) => Ok(id),
      Ok(value: []) => const Err(WalletRegistrationNotFoundFailure()),
      Ok() => const Err(UnreadableWalletFailure()),
      Err(:final failure) => Err(failure),
    };
  }

  /// Attaches a label and a birthday to the matching public wallet without
  /// replacing anything the user already has. Signer, device and default
  /// flag are never touched.
  Future<Result<({bool label, bool birthday}), SecretFailure>>
  restorePublicProperties({
    required String view,
    required BitcoinNetwork network,
    required String external,
    required String internal,
    required String? label,
    required DateTime? birthday,
  }) async {
    final applied = await boundary<({bool label, bool birthday})?>(
      () => guardedTransaction(
        _database,
        () async {
          final matches = _matches(
            await _listRows(view, networkCode: storedWalletNetwork(network)),
            external,
            internal,
          );
          if (matches.length != 1) return null;
          final row = matches.single;
          final id = row.read<String>('id');
          final localLabel = row.read<String?>('label');
          final localBirthday = row.read<String?>('birthday');
          final newLabel =
              label != null &&
              label.trim().isNotEmpty &&
              (localLabel == null || localLabel.trim().isEmpty);
          final newBirthday = birthday != null && localBirthday == null;
          if (newLabel || newBirthday) {
            await (_database.update(_database.walletMembers)..where(
                  (member) =>
                      member.viewId.equals(view) & member.walletId.equals(id),
                ))
                .write(
                  WalletMembersCompanion(
                    label: newLabel ? Value(label) : const Value.absent(),
                    birthday: newBirthday
                        ? Value(birthday.toIso8601String())
                        : const Value.absent(),
                  ),
                );
          }
          return (label: newLabel, birthday: newBirthday);
        },
        catalogueChanged: (report) =>
            report?.label == true || report?.birthday == true,
      ),
      orElse: StoreSecretFailure.new,
    );
    return switch (applied) {
      Ok(value: final report?) => Ok(report),
      Ok() => const Err(WalletRegistrationNotFoundFailure()),
      Err(:final failure) => Err(failure),
    };
  }

  /// The Bitcoin wallets of [network] visible in [view], each with a verdict of
  /// exclusivity for its descriptor public keys.
  ///
  /// A recipient key is the x-only public key of an extended public key in the
  /// descriptor: the descriptor's text,
  /// its checksum, its script and its derivation do not matter. A wallet is
  /// exclusive only if no other view lists it or holds its seed, and none of
  /// its keys is carried by another wallet of the network, in any view. Only
  /// [view]'s own wallets are returned: nothing of another view, descriptor
  /// or identifier, ever leaves.
  Future<Result<List<BackupCandidate>, SecretFailure>> backupCandidates(
    String view,
    BitcoinNetwork network,
  ) => boundary(() async {
    final rows = await _database
        .customSelect(
          '''
          SELECT w.id AS id, w.network AS network,
            w.external_descriptor AS external_descriptor,
            w.internal_descriptor AS internal_descriptor,
            (SELECT count(*) FROM views v WHERE
              EXISTS (SELECT 1 FROM wallet_members m
                WHERE m.view_id = v.id AND m.wallet_id = w.id)
              OR EXISTS (SELECT 1 FROM view_members c
                WHERE c.view_id = v.id
                  AND c.member = 'secret:' || w.secret_fingerprint)) AS views,
            EXISTS (SELECT 1 FROM wallet_members m
              WHERE m.view_id = ? AND m.wallet_id = w.id) AS visible
          FROM wallets w
          ORDER BY w.id
          ''',
          variables: [Variable(view)],
          readsFrom: {
            _database.wallets,
            _database.views,
            _database.walletMembers,
            _database.viewMembers,
          },
        )
        .get();
    // Holders are compared across every network and every view: a network only
    // filters which wallets are reported, never who else carries a key.
    final extracted = <String, ({Set<String> keys, bool complete})>{};
    final owners = <String, Set<String>>{};
    for (final row in rows) {
      final id = row.read<String>('id');
      final external = extractRecipientKeys(
        row.read<String>('external_descriptor'),
      );
      final internal = extractRecipientKeys(
        row.read<String>('internal_descriptor'),
      );
      final own = {...external.keys, ...internal.keys};
      extracted[id] = (
        keys: own,
        complete: external.complete && internal.complete,
      );
      for (final key in own) {
        (owners[key] ??= {}).add(id);
      }
    }
    final wanted = storedWalletNetwork(network);
    final visible = {
      for (final row in rows)
        if (row.read<int>('visible') == 1) row.read<String>('id'),
    };
    return List<BackupCandidate>.unmodifiable([
      for (final row in rows)
        if (row.read<int>('visible') == 1 &&
            row.read<String>('network') == wanted)
          BackupCandidate(
            walletId: row.read<String>('id'),
            exclusive: _isExclusive(
              views: row.read<int>('views'),
              extraction: extracted[row.read<String>('id')],
              owners: owners,
            ),
            ambiguousHere: !_isExclusive(
              views: 1,
              extraction: extracted[row.read<String>('id')],
              owners: {
                for (final entry in owners.entries)
                  entry.key: entry.value.intersection(visible),
              },
            ),
          ),
    ]);
  }, orElse: FetchSecretFailure.new);

  /// Exclusive only with a key to speak for: no extraction, a failed one or a
  /// key another wallet carries is never a positive verdict.
  static bool _isExclusive({
    required int views,
    required ({Set<String> keys, bool complete})? extraction,
    required Map<String, Set<String>> owners,
  }) =>
      views == 1 &&
      extraction != null &&
      extraction.complete &&
      extraction.keys.isNotEmpty &&
      extraction.keys.every((key) => owners[key]?.length == 1);

  List<QueryRow> _matches(
    List<QueryRow> rows,
    String external,
    String internal,
  ) {
    String canonical(String descriptor) =>
        canonicalPublicDescriptor(descriptor);
    return [
      for (final row in rows)
        if (decodeWalletRegistration(row.data) != null &&
            canonical(row.read<String>('external_descriptor')) ==
                canonical(external) &&
            canonical(row.read<String>('internal_descriptor')) ==
                canonical(internal))
          row,
    ];
  }

  Future<Result<List<Fingerprint>, SecretFailure>> referencedFingerprints(
    String view,
  ) => boundary(() async {
    final rows = await _listRows(view);
    final fingerprints = <Fingerprint>{
      for (final row in rows)
        ?Fingerprint.tryParse(row.read<String>('master_fingerprint')),
    };
    return List.unmodifiable(fingerprints);
  }, orElse: FetchSecretFailure.new);

  /// Seeds held by every locally signing wallet a view lists, in every view.
  /// The physical deletion check passes [membershipsBesides] to include local
  /// wallet rows awaiting native deletion, parent seeds of recorded
  /// derivations, and seed memberships in the other views. The current view's
  /// seed membership may be left over from the wallet it removed.
  /// An invalid custody reference fails the read.
  Future<Result<Set<Fingerprint>, SecretFailure>> custodyFingerprints({
    String? membershipsBesides,
  }) => boundary(() async {
    final rows = await _database
        .customSelect(
          "SELECT secret_fingerprint AS seed FROM wallets w WHERE signer = 'local' "
          'AND (? IS NOT NULL OR EXISTS (SELECT 1 FROM wallet_members m '
          'WHERE m.wallet_id = w.id)) '
          'UNION ALL '
          'SELECT substr(member, 8) AS seed FROM view_members '
          "WHERE member LIKE 'secret:%' AND ? IS NOT NULL AND view_id <> ? "
          'UNION ALL '
          'SELECT parent_fingerprint AS seed FROM derivations WHERE ? IS NOT NULL',
          variables: [
            Variable(membershipsBesides),
            Variable(membershipsBesides),
            Variable(membershipsBesides),
            Variable(membershipsBesides),
          ],
          readsFrom: {
            _database.wallets,
            _database.walletMembers,
            _database.viewMembers,
            _database.derivations,
          },
        )
        .get();
    final fingerprints = <Fingerprint>{};
    for (final row in rows) {
      final fingerprint = Fingerprint.tryParse(row.read<String?>('seed') ?? '');
      if (fingerprint == null) {
        throw const FormatException('invalid custody reference');
      }
      fingerprints.add(fingerprint);
    }
    return Set.unmodifiable(fingerprints);
  }, orElse: FetchSecretFailure.new);

  Future<Result<List<BitcoinRecoveryWallet>, SecretFailure>> recoveryWallets(
    String view,
  ) async {
    final rows = await boundary(
      () => _listRows(view),
      orElse: FetchSecretFailure.new,
    );
    if (rows case Err(:final failure)) return Err(failure);
    final wallets = <BitcoinRecoveryWallet>[];
    for (final row in (rows as Ok<List<QueryRow>, SecretFailure>).value) {
      if (row.data case {'signer': 'local', 'network': final String code}
          when code.startsWith('bitcoin')) {
        final registration = decodeWalletRegistration(row.data);
        if (registration case WalletRegistration(
          network: final BitcoinNetwork network,
          secretFingerprint: final Fingerprint fingerprint,
        )) {
          final data = row.data;
          if (data case {
            'external_descriptor': final String external,
            'internal_descriptor': final String internal,
          }) {
            wallets.add(
              BitcoinRecoveryWallet(
                id: registration.id,
                network: network,
                fingerprint: fingerprint,
                scriptType: registration.scriptType,
                isDefault: registration.isDefault,
                descriptors: (external: external, internal: internal),
              ),
            );
            continue;
          }
        }
        return const Err(UnreadableWalletFailure());
      }
    }
    return Ok(List.unmodifiable(wallets));
  }

  Future<Result<WalletSelection, SecretFailure>> listForNetwork(
    String view,
    Network network,
  ) async {
    final networkCode = storedWalletNetwork(network);
    if (networkCode == null) return const Err(UnsupportedNetworkFailure());
    final result = await boundary(
      () => _listRows(view, networkCode: networkCode),
      orElse: FetchSecretFailure.new,
    );
    return result.fold((rows) {
      final wallets = [
        for (final row in rows) ?decodeWalletRegistration(row.data),
      ];
      return rows.isNotEmpty && wallets.isEmpty
          ? const Err(UnreadableWalletFailure())
          : Ok(
              WalletSelection(
                wallets,
                isComplete: wallets.length == rows.length,
              ),
            );
    }, Err.new);
  }

  Future<List<QueryRow>> _listRows(
    String view, {
    String? networkCode,
    bool defaultsOnly = false,
  }) => _database
      .customSelect(
        '''
          SELECT $_memberColumns
          FROM wallet_members m JOIN wallets w ON w.id = m.wallet_id
          WHERE m.view_id = ?
          ${networkCode == null ? '' : 'AND w.network = ?'}
          ${defaultsOnly ? 'AND m.is_default = 1' : ''}
          ORDER BY w.id
          ''',
        variables: [
          Variable(view),
          if (networkCode != null) Variable(networkCode),
        ],
        readsFrom: {_database.wallets, _database.walletMembers},
      )
      .get();

  Future<Result<List<String>, SecretFailure>> walletIds(
    String view, {
    String? walletId,
  }) => boundary(() async {
    final rows =
        await (_database.select(_database.walletMembers)
              ..where(
                (row) =>
                    row.viewId.equals(view) &
                    (walletId == null
                        ? const Constant(true)
                        : row.walletId.equals(walletId)),
              )
              ..orderBy([(row) => OrderingTerm.asc(row.walletId)]))
            .get();
    return [for (final row in rows) row.walletId];
  }, orElse: FetchSecretFailure.new);

  Future<Result<Set<String>, SecretFailure>> recoveryWalletIdsForSeed(
    Fingerprint seed,
  ) => boundary(() async {
    final rows = await (_database.select(
      _database.wallets,
    )..where((row) => row.secretFingerprint.equals(seed.hex))).get();
    return {for (final row in rows) row.id};
  }, orElse: FetchSecretFailure.new);

  Future<Result<Set<NetworkEnv>, SecretFailure>> recoveryNetworksForSeed(
    Fingerprint seed,
  ) async {
    final result = await boundary(
      () => _database
          .customSelect(
            '''
            SELECT network, 0 AS receipt
            FROM seed_custody_networks WHERE fingerprint = ?
            UNION SELECT network, 0 FROM wallets
            WHERE secret_fingerprint = ? AND signer = 'local'
            UNION SELECT NULL, 1 FROM seed_custody_networks
            WHERE fingerprint = '' AND network = ?
            ''',
            variables: [
              Variable(seed.hex),
              Variable(seed.hex),
              const Variable(seedCustodyHistoryReceipt),
            ],
            readsFrom: {_database.seedCustodyNetworks, _database.wallets},
          )
          .get(),
      orElse: FetchSecretFailure.new,
    );
    return result.fold((rows) {
      final networks = <NetworkEnv>{};
      var complete = false;
      for (final row in rows) {
        if (row.read<int>('receipt') == 1) {
          complete = true;
          continue;
        }
        final code = row.data['network'];
        final network = code is String
            ? tryNetworkFromPersistenceCode(code)
            : null;
        if (network == null) return const Err(UnreadableWalletFailure());
        networks.add(network.env);
      }
      // Surviving rows alone cannot exclude networks of wallets removed
      // before tracking began. An empty scope tells Exchange to check both.
      return Ok(complete ? networks : const {});
    }, Err.new);
  }

  Future<Result<List<String>, SecretFailure>> walletHolderIds(String id) =>
      boundary(() async {
        final rows = await (_database.select(
          _database.walletMembers,
        )..where((row) => row.walletId.equals(id))).get();
        return [for (final row in rows) row.viewId];
      }, orElse: FetchSecretFailure.new);

  Future<Result<WalletRegistration, SecretFailure>> readRecoveryWallet(
    String id,
  ) async {
    final result = await boundary(
      () => _database
          .customSelect(
            'SELECT * FROM wallets WHERE id = ?',
            variables: [Variable(id)],
            readsFrom: {_database.wallets},
          )
          .getSingleOrNull(),
      orElse: FetchSecretFailure.new,
    );
    return result.fold((row) {
      if (row == null) return const Err(WalletRegistrationNotFoundFailure());
      final wallet = decodeWalletRegistration(row.data);
      return wallet == null ? const Err(UnreadableWalletFailure()) : Ok(wallet);
    }, Err.new);
  }

  Future<Result<RegisteredWallet?, SecretFailure>> find(
    String view,
    String id,
  ) => boundary(() async {
    final row = await _findRow(view, id);
    return row == null ? null : _decode(row.data);
  }, orElse: FetchSecretFailure.new);

  Future<Result<WalletRegistration, SecretFailure>> read(
    String view,
    String id,
  ) async {
    final result = await boundary(
      () => _findRow(view, id),
      orElse: FetchSecretFailure.new,
    );
    return result.fold((row) {
      if (row == null) return const Err(WalletRegistrationNotFoundFailure());
      final wallet = decodeWalletRegistration(row.data);
      return wallet == null ? const Err(UnreadableWalletFailure()) : Ok(wallet);
    }, Err.new);
  }

  Future<QueryRow?> _findRow(String view, String id) => _database
      .customSelect(
        '''
      SELECT $_memberColumns
      FROM wallet_members m JOIN wallets w ON w.id = m.wallet_id
      WHERE w.id = ? AND m.view_id = ?
      ''',
        variables: [Variable(id), Variable(view)],
        readsFrom: {_database.wallets, _database.walletMembers},
      )
      .getSingleOrNull();

  Future<Result<List<RegisteredWalletDescriptor>, SecretFailure>> descriptors({
    String? foregroundView,
    bool installationWide = false,
  }) => boundary(() async {
    final rows = await _database
        .customSelect(
          '''
      SELECT w.id, w.network, w.external_descriptor, w.internal_descriptor
      FROM wallets w
      WHERE ? OR EXISTS (
        SELECT 1 FROM wallet_members m JOIN views v ON v.id = m.view_id
        WHERE m.wallet_id = w.id
          AND (v.id = ? OR (? IS NULL AND v.background_enabled = 1))
      )
      ORDER BY w.id
      ''',
          variables: [
            Variable(installationWide),
            Variable(foregroundView),
            Variable(foregroundView),
          ],
          readsFrom: {
            _database.wallets,
            _database.views,
            _database.walletMembers,
          },
        )
        .get();
    return List.unmodifiable(
      rows.map(
        (row) => RegisteredWalletDescriptor(
          id: row.read<String>('id'),
          network: row.read<String>('network'),
          externalDescriptor: row.read<String>('external_descriptor'),
          internalDescriptor: row.read<String>('internal_descriptor'),
        ),
      ),
    );
  }, orElse: FetchSecretFailure.new);

  /// Lists a wallet in [view] with the properties the registration carries.
  ///
  /// A wallet whose shared row already exists is attached to [view] after its
  /// whole identity matches: network, signer, fingerprints, public key and
  /// descriptors, checksums ignored. A wallet [view] already lists, and any
  /// other wallet under the same identifier wherever it is listed, is
  /// [WalletAlreadyRegisteredFailure], never an overwrite: the outcome is the
  /// same whether or not another view lists it.
  ///
  /// A seed [view] does not hold yet is taken only with [seedProved], the
  /// session's proof of the words; without it the seed is not found, whoever
  /// else holds it. A secret no locally signing wallet of [view] holds needs
  /// a tested backup first (D66, D97): no seed without a backup is attached
  /// to a protected view, whether or not the view already lists its `secret:`
  /// membership or another view holds the seed. A second wallet of a seed a
  /// local wallet of [view] holds adds no seed, so it keeps the legacy path. The decision and the insert run under
  /// the same write lock as a credential change, so a concurrent PIN cannot
  /// slip between them.
  Future<Result<void, SecretFailure>> register(
    RegisteredWallet wallet, {
    required String view,
    required BackupGuard guard,
    required bool seedProved,
    Future<Result<void, SecretFailure>> Function(bool existingSecretMember)?
    prepareProperties,
    required bool Function() stillCurrent,
  }) async {
    SecretFailure? refused;
    final result = await boundary(
      () => inventoryWriteTransaction(_database, () async {
        final secret = wallet.secretFingerprint;
        if (wallet.signer == 'local'
            ? secret != wallet.masterFingerprint || secret == null
            : secret != null) {
          throw const _InvalidRegistration();
        }
        await serializeInventoryWrites(_database);
        // The caller's view, decided before it called, is the only one this
        // write may land in.
        if (!stillCurrent()) throw const InventorySessionEnded();
        final shared = await (_database.select(
          _database.wallets,
        )..where((row) => row.id.equals(wallet.id))).getSingleOrNull();
        if (shared != null) {
          // An identifier names a wallet, not a proof of it: another wallet
          // with the same identifier, listed here or in a hidden view, is
          // the duplicate this view could see anyway, never an overwrite.
          if (!_sameIdentity(shared, wallet)) return false;
          final listed =
              await (_database.select(_database.walletMembers)..where(
                    (row) =>
                        row.viewId.equals(view) &
                        row.walletId.equals(wallet.id),
                  ))
                  .getSingleOrNull();
          if (listed != null) return false;
        }
        final member = secret == null ? null : 'secret:$secret';
        final known = member == null
            ? null
            : await (_database.select(_database.viewMembers)..where(
                    (row) =>
                        row.viewId.equals(view) & row.member.equals(member),
                  ))
                  .getSingleOrNull();
        if (secret != null && known == null && !seedProved) {
          // The fingerprint is public and 32 bits wide: naming it is not a
          // right to the seed, held by another view or by none.
          refused = secretNotInViewFailure;
          return false;
        }
        final existingSecretMember = secret != null && known != null;
        if (await _isProtected(view)) {
          final members = await viewSecrets(_database, view);
          final newSecret = secret == null
              ? null
              : Fingerprint.tryParse(secret);
          if (secret != null && known == null && newSecret == null) {
            throw const _InvalidRegistration();
          }
          // A membership that still exists proves nothing: after the last
          // wallet and its seed are gone the view keeps its `secret:` entry,
          // so importing the same words again must still earn a backup. Only a
          // seed a locally signing wallet of this view already holds is
          // protected, and a second wallet of it adds no seed. Wallets of
          // other views never decide it: the proof owed must read the same
          // whether or not a hidden view holds the seed.
          var heldHere = false;
          if (newSecret != null && known != null) {
            heldHere = (await _listRows(view)).any(
              (row) =>
                  row.read<String>('signer') == 'local' &&
                  row.read<String?>('secret_fingerprint') == secret,
            );
          }
          final addsSeed = newSecret != null && !heldHere;
          if (addsSeed || prepareProperties != null) {
            final replacement = wallet.id;
            if (addsSeed) {
              refused = await guard.require(
                [...members, newSecret],
                replacingWallet: prepareProperties == null ? null : replacement,
                // Unconditional: this seed owes a proof whether or not its
                // words are stored, so presence cannot decide it.
                newSecrets: {newSecret},
              );
            } else if (prepareProperties != null) {
              refused = await guard.requirePreserved(
                members.where((item) => item != newSecret),
                replacingWallet: replacement,
              );
            }
            if (refused != null) return false;
          }
        }
        if (shared == null) {
          // A claim, never an overwrite: another connection that took the
          // identifier first makes this one the duplicate.
          final claimed = await _database
              .into(_database.wallets)
              .insertReturningOrNull(
                WalletsCompanion.insert(
                  id: wallet.id,
                  secretFingerprint: Value(secret),
                  masterFingerprint: wallet.masterFingerprint,
                  signer: wallet.signer,
                  network: wallet.network,
                  xpub: wallet.xpub,
                  externalDescriptor: wallet.externalDescriptor,
                  internalDescriptor: wallet.internalDescriptor,
                  label: Value(wallet.label),
                  birthday: Value(wallet.birthday),
                  isDefault: wallet.isDefault,
                ),
                onConflict: DoNothing(target: [_database.wallets.id]),
              );
          if (claimed == null) return false;
        }
        // Backup evidence belongs to the seed, wherever it is held: a seed
        // the installation already holds, or a wallet row it already has,
        // keeps its proof, never downgraded by an import from this view.
        final preserveEvidence =
            existingSecretMember ||
            shared != null ||
            (secret != null &&
                await DeletionIntentRepository(_database).seedHeld(secret));
        if (await prepareProperties?.call(preserveEvidence) case Err()) {
          throw const _InvalidRegistration();
        }
        if (member != null) {
          await _database
              .into(_database.viewMembers)
              .insertOnConflictUpdate(
                ViewMembersCompanion.insert(viewId: view, member: member),
              );
        }
        // A holder is back: nothing it holds is to be deleted any more.
        final intents = DeletionIntentRepository(_database);
        await intents.cancelWallet(wallet.id);
        if (secret != null) await intents.cancelSeed(secret);
        await _database
            .into(_database.walletMembers)
            .insert(
              WalletMembersCompanion.insert(
                viewId: view,
                walletId: wallet.id,
                label: Value(wallet.label),
                birthday: Value(wallet.birthday),
                isDefault: wallet.isDefault,
              ),
            );
        return true;
      }, catalogueChanged: (inserted) => inserted),
      orElse: StoreSecretFailure.new,
    );
    final refusal = refused;
    if (refusal != null) return Err(refusal);
    return result.fold(
      (inserted) => inserted
          ? const Ok(null)
          : const Err(WalletAlreadyRegisteredFailure()),
      Err.new,
    );
  }

  static bool _sameIdentity(Wallet shared, RegisteredWallet wallet) =>
      shared.secretFingerprint == wallet.secretFingerprint &&
      shared.masterFingerprint == wallet.masterFingerprint &&
      shared.signer == wallet.signer &&
      shared.network == wallet.network &&
      shared.xpub == wallet.xpub &&
      canonicalPublicDescriptor(shared.externalDescriptor) ==
          canonicalPublicDescriptor(wallet.externalDescriptor) &&
      canonicalPublicDescriptor(shared.internalDescriptor) ==
          canonicalPublicDescriptor(wallet.internalDescriptor);

  Future<bool> _isProtected(String view) async {
    final row = await (_database.select(
      _database.views,
    )..where((row) => row.id.equals(view))).getSingleOrNull();
    return row?.credentialId != null;
  }

  /// Writes [view]'s own properties of the wallet; another view listing it
  /// keeps its own.
  Future<Result<void, SecretFailure>> updateProperties({
    required String view,
    required String id,
    required String? label,
    required DateTime? birthday,
    required bool isDefault,
  }) async => (await boundary(
    () => guardedTransaction(_database, () async {
      await serializeInventoryWrites(_database);
      final previous = await _requireWallet(view, id);
      final storedBirthday = birthday?.toIso8601String();
      if (previous.label == label &&
          previous.birthday == storedBirthday &&
          previous.isDefault == isDefault) {
        return false;
      }
      final update = _database.update(_database.walletMembers)
        ..where(
          (member) => member.viewId.equals(view) & member.walletId.equals(id),
        );
      await update.write(
        WalletMembersCompanion(
          label: Value(label),
          birthday: Value(storedBirthday),
          isDefault: Value(isDefault),
        ),
      );
      return previous.label != label || previous.isDefault != isDefault;
    }, catalogueChanged: (changed) => changed),
    orElse: StoreSecretFailure.new,
  )).map((_) {});

  /// Removes the wallet from [view], whoever else lists it: the outcome never
  /// depends on another view.
  ///
  /// The shared row goes with the last view listing it, in the same
  /// transaction that records the deletion of its native store. A view that
  /// lists no other local wallet of the seed and no BIP85 child of it lets
  /// the seed go too once its tested backup is verified; without that proof
  /// the view keeps the seed's membership, so the words stay where the user
  /// can see them. A seed nothing holds any more is recorded for deletion.
  /// Nothing physical is deleted here: the recorded deletions wait for the
  /// custody coordinator.
  Future<Result<void, SecretFailure>> remove({
    required String view,
    required String id,
    required BackupGuard guard,
    required bool Function() stillCurrent,
    bool checkDependencies = false,
    ViewWalletDependencies? dependencies,
  }) async {
    SecretFailure? refused;
    final result = await boundary(
      () => guardedTransaction(_database, () async {
        await serializeInventoryWrites(_database);
        if (!stillCurrent()) throw const InventorySessionEnded();
        final wallet = await _requireWallet(view, id);
        if (checkDependencies) {
          refused = wallet.isDefault
              ? secretInUseFailure
              : await walletDependencyVeto(
                  dependencies,
                  {
                    for (final row in await _listRows(view))
                      row.read<String>('id'),
                  },
                  {id},
                );
          if (refused != null) return false;
        }
        await (_database.delete(_database.walletMembers)..where(
              (member) =>
                  member.viewId.equals(view) & member.walletId.equals(id),
            ))
            .go();
        final intents = DeletionIntentRepository(_database);
        if (!await intents.walletHeld(id)) {
          await intents.releaseWallet(id, wallet.network);
        }
        final secret = wallet.signer == 'local'
            ? Fingerprint.tryParse(wallet.secretFingerprint ?? '')
            : null;
        if (secret != null && await _releasable(view, secret, guard)) {
          await (_database.delete(_database.viewMembers)..where(
                (member) =>
                    member.viewId.equals(view) &
                    member.member.equals('secret:${secret.hex}'),
              ))
              .go();
        }
        if (secret != null) await intents.releaseSeedIfUnheld(secret.hex);
        return true;
      }, catalogueChanged: (removed) => removed),
      orElse: TrashSecretFailure.new,
    );
    final refusal = refused;
    return refusal == null ? result.map((_) {}) : Err(refusal);
  }

  /// Whether [view] can let [secret] go with its last wallet: no other local
  /// wallet of it listed, no BIP85 child of it recorded, and a verified
  /// backup. An unknown backup keeps it.
  Future<bool> _releasable(
    String view,
    Fingerprint secret,
    BackupGuard guard,
  ) async {
    final others = (await _listRows(view)).any(
      (row) =>
          row.read<String>('signer') == 'local' &&
          row.read<String?>('secret_fingerprint') == secret.hex,
    );
    if (others) return false;
    final children =
        await (_database.select(_database.derivations)
              ..where((row) => row.parentFingerprint.equals(secret.hex))
              ..limit(1))
            .get();
    if (children.isNotEmpty) return false;
    return await guard.requireTested(secret) == null;
  }

  Future<RegisteredWallet> _requireWallet(String view, String id) async =>
      switch (await find(view, id)) {
        Ok(value: final wallet?) => wallet,
        _ => throw const _InvalidRegistration(),
      };

  static RegisteredWallet _decode(Map<String, Object?> row) => RegisteredWallet(
    id: row['id'] as String,
    secretFingerprint: row['secret_fingerprint'] as String?,
    masterFingerprint: row['master_fingerprint'] as String,
    signer: row['signer'] as String,
    network: row['network'] as String,
    xpub: row['xpub'] as String,
    externalDescriptor: row['external_descriptor'] as String,
    internalDescriptor: row['internal_descriptor'] as String,
    label: row['label'] as String?,
    birthday: row['birthday'] as String?,
    isDefault: row['is_default'] == 1,
  );
}

/// A wallet as [view] lists it: the shared row with the view's own label,
/// birthday and default flag.
const _memberColumns = '''
  w.id AS id, w.secret_fingerprint AS secret_fingerprint,
  w.master_fingerprint AS master_fingerprint, w.signer AS signer,
  w.network AS network, w.xpub AS xpub,
  w.external_descriptor AS external_descriptor,
  w.internal_descriptor AS internal_descriptor,
  m.label AS label, m.birthday AS birthday, m.is_default AS is_default''';

final class _InvalidRegistration implements Exception {
  const _InvalidRegistration();
}

/// A descriptor without its checksum, the form two copies of one public
/// descriptor are compared in.
String canonicalPublicDescriptor(String descriptor) =>
    descriptor.trim().split('#').first;

/// The descriptor public keys of a descriptor: the x-only public key of each
/// extended public key in it, hex. Private keys, literal keys and anything that
/// does not parse yield none.
({Set<String> keys, bool complete}) extractRecipientKeys(String descriptor) {
  final keys = <String>{};
  var complete = true;
  for (final match in _extendedPublicKey.allMatches(descriptor)) {
    try {
      final key = Bip32Keys.fromBase58(
        match.group(0) ?? '',
        bypassVersion: true,
      );
      final bytes = key.public;
      // Compressed point: drop the parity byte.
      if (key.private == null && bytes.length == 33) {
        keys.add(hex.encode(bytes.sublist(1)));
      } else {
        complete = false;
      }
    } on FormatException {
      complete = false;
    } on ArgumentError {
      complete = false;
    }
  }
  return (keys: keys, complete: complete);
}

/// The descriptor public keys of a descriptor, hex; empty when none could be
/// extracted.
Set<String> recipientKeys(String descriptor) =>
    extractRecipientKeys(descriptor).keys;

final _extendedPublicKey = RegExp(
  r'[xyztuvXYZTUV]pub[1-9A-HJ-NP-Za-km-z]{100,112}',
);
