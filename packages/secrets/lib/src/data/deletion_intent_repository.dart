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

  /// Whether any view holds the seed's membership or any locally signing
  /// wallet row still names it.
  Future<bool> seedHeld(String fingerprint) async =>
      (await _database
              .customSelect(
                'SELECT 1 FROM view_members WHERE member = ? '
                'UNION ALL '
                "SELECT 1 FROM wallets WHERE signer = 'local' "
                'AND secret_fingerprint = ? LIMIT 1',
                variables: [
                  Variable('secret:$fingerprint'),
                  Variable(fingerprint),
                ],
                readsFrom: {_database.viewMembers, _database.wallets},
              )
              .get())
          .isNotEmpty;

  /// Removes the wallet row no view lists any more and records the deletion
  /// of its native store.
  Future<void> releaseWallet(String id, String network) async {
    await (_database.delete(
      _database.wallets,
    )..where((row) => row.id.equals(id))).go();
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

  Future<List<PendingDeletion>> pending() async => [
    for (final row
        in await (_database.select(_database.deletionIntents)..orderBy([
              (row) => OrderingTerm(expression: row.kind),
              (row) => OrderingTerm(expression: row.identity),
            ]))
            .get())
      (kind: row.kind, identity: row.identity, network: row.network),
  ];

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
