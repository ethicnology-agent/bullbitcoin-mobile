import 'package:drift/drift.dart';
import 'package:meta/meta.dart';

import 'secrets_database.dart';
import 'secrets_database.drift.dart';

/// A physical deletion decided in the same transaction that removed its last
/// holder, and kept until the deletion is confirmed.
typedef PendingDeletion = ({String kind, String identity, String network});

const seedDeletion = 'seed';
const walletNativeDeletion = 'wallet_native';

/// The deletion intents and the installation-wide holder checks they rest on.
/// Every method runs in the caller's transaction when there is one.
final class DeletionIntentRepository {
  final SecretsDatabase _database;

  @internal
  const DeletionIntentRepository(this._database);

  /// Whether any view lists the wallet.
  Future<bool> walletHeld(String id) async =>
      (await (_database.select(_database.walletMembers)
                ..where((row) => row.walletId.equals(id))
                ..limit(1))
              .get())
          .isNotEmpty;

  /// Whether any view holds the seed's membership or lists a locally signing
  /// wallet of it, or any BIP85 child of it is recorded: children are
  /// re-derived from their parent, so its words stay. A row no view lists
  /// any more waits for its own deletion and holds nothing.
  Future<bool> seedHeld(String fingerprint) async =>
      (await _database
              .customSelect(
                'SELECT 1 FROM view_members WHERE member = ? '
                'UNION ALL '
                "SELECT 1 FROM wallets w WHERE w.signer = 'local' "
                'AND w.secret_fingerprint = ? AND EXISTS ('
                'SELECT 1 FROM wallet_members m WHERE m.wallet_id = w.id) '
                'UNION ALL '
                'SELECT 1 FROM derivations WHERE parent_fingerprint = ? '
                'LIMIT 1',
                variables: [
                  Variable('secret:$fingerprint'),
                  Variable(fingerprint),
                  Variable(fingerprint),
                ],
                readsFrom: {
                  _database.viewMembers,
                  _database.wallets,
                  _database.walletMembers,
                  _database.derivations,
                },
              )
              .get())
          .isNotEmpty;

  /// Records the deletion of the native store of a wallet no view lists any
  /// more. The shared row stays, with its descriptors and signer data, until
  /// the store is deleted: an interrupted deletion can always resume.
  Future<void> releaseWallet(String id, String network) async {
    await _database
        .into(_database.deletionIntents)
        .insert(
          DeletionIntentsCompanion.insert(
            kind: walletNativeDeletion,
            identity: id,
            network: network,
          ),
          mode: InsertMode.insertOrIgnore,
        );
  }

  /// Records the deletion of a seed nothing in the inventory holds any more.
  Future<void> releaseSeedIfUnheld(String fingerprint) async {
    if (await seedHeld(fingerprint)) return;
    await _database
        .into(_database.deletionIntents)
        .insert(
          DeletionIntentsCompanion.insert(
            kind: seedDeletion,
            identity: fingerprint,
            network: '',
          ),
          mode: InsertMode.insertOrIgnore,
        );
  }

  /// A holder is back: what it holds is no longer to delete.
  Future<void> cancelWallet(String id) async =>
      (_database.delete(_database.deletionIntents)..where(
            (row) =>
                row.kind.equals(walletNativeDeletion) & row.identity.equals(id),
          ))
          .go();

  Future<void> cancelSeed(String fingerprint) async =>
      (_database.delete(_database.deletionIntents)..where(
            (row) =>
                row.kind.equals(seedDeletion) &
                row.identity.equals(fingerprint),
          ))
          .go();

  /// Native stores first: a wallet's row, which keeps its seed referenced,
  /// goes before its seed is judged.
  Future<List<PendingDeletion>> pending() async => [
    for (final row
        in await (_database.select(_database.deletionIntents)..orderBy([
              (row) =>
                  OrderingTerm(expression: row.kind, mode: OrderingMode.desc),
              (row) => OrderingTerm(expression: row.identity),
            ]))
            .get())
      (kind: row.kind, identity: row.identity, network: row.network),
  ];

  /// The store of [intent] is deleted: its shared row goes, unless a view
  /// lists the wallet again, and the deletion is forgotten, in one
  /// transaction.
  Future<void> finishWallet(PendingDeletion intent) => _database.transaction(
    () async {
      if (!await walletHeld(intent.identity)) {
        await _database.customStatement(
          'INSERT OR IGNORE INTO seed_custody_networks (fingerprint, network) '
          'SELECT secret_fingerprint, network FROM wallets WHERE id = ? '
          "AND signer = 'local' AND secret_fingerprint IS NOT NULL",
          [intent.identity],
        );
        await (_database.delete(
          _database.wallets,
        )..where((row) => row.id.equals(intent.identity))).go();
      }
      await clear(intent);
    },
  );

  Future<List<String>> seedNetworks(String fingerprint) async => [
    for (final row
        in await _database
            .customSelect(
              'SELECT network FROM seed_custody_networks WHERE fingerprint = ? '
              'UNION SELECT network FROM wallets '
              "WHERE secret_fingerprint = ? AND signer = 'local'",
              variables: [Variable(fingerprint), Variable(fingerprint)],
              readsFrom: {_database.seedCustodyNetworks, _database.wallets},
            )
            .get())
      row.read<String>('network'),
  ];

  Future<void> finishSeed(PendingDeletion intent) =>
      _database.transaction(() async {
        await (_database.delete(
          _database.seedCustodyNetworks,
        )..where((row) => row.fingerprint.equals(intent.identity))).go();
        await clear(intent);
      });

  /// Forgets a deletion once it is confirmed.
  Future<void> clear(PendingDeletion intent) async =>
      (_database.delete(_database.deletionIntents)..where(
            (row) =>
                row.kind.equals(intent.kind) &
                row.identity.equals(intent.identity) &
                row.network.equals(intent.network),
          ))
          .go();
}
