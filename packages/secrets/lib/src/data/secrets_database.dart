import 'package:drift/drift.dart';
import 'package:meta/meta.dart';

import 'secrets_database.drift.dart';

class Wallets extends Table {
  @internal
  Wallets();

  TextColumn get id => text()();
  TextColumn get secretFingerprint => text().nullable()();
  TextColumn get masterFingerprint => text()();
  TextColumn get signer => text()();
  TextColumn get network => text()();
  TextColumn get xpub => text()();
  TextColumn get externalDescriptor => text()();
  TextColumn get internalDescriptor => text()();
  TextColumn get label => text().nullable()();
  TextColumn get birthday => text().nullable()();
  BoolColumn get isDefault => boolean()();

  @override
  Set<Column> get primaryKey => {id};
}

class Derivations extends Table {
  @internal
  Derivations();

  TextColumn get parentFingerprint => text()();
  TextColumn get path => text()();
  TextColumn get application => text()();
  TextColumn get status => text()();
  TextColumn get alias => text().nullable()();

  @override
  Set<Column> get primaryKey => {parentFingerprint, path};
}

class Credentials extends Table {
  @internal
  Credentials();

  TextColumn get id => text()();
  TextColumn get scheme => text()();
  BlobColumn get salt => blob()();
  TextColumn get params => text()();
  BlobColumn get verifier => blob()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('AccessViewRow')
class Views extends Table {
  @internal
  Views();

  TextColumn get id => text()();
  TextColumn get name => text()();
  BoolColumn get backgroundEnabled =>
      boolean().withDefault(const Constant(true))();
  TextColumn get credentialId =>
      text().nullable().references(Credentials, #id)();

  @override
  Set<Column> get primaryKey => {id};
}

/// Custody membership only: `secret:<fingerprint>` rows, the seeds and BIP85
/// parents a view may use. Wallets are listed through [WalletMembers].
class ViewMembers extends Table {
  @internal
  ViewMembers();

  TextColumn get viewId =>
      text().references(Views, #id, onDelete: KeyAction.cascade)();
  TextColumn get member => text()();

  @override
  Set<Column> get primaryKey => {viewId, member};
}

/// The one authority on which wallets a view lists, seed-backed or watch-only,
/// with the properties that view keeps for each: two views holding one wallet
/// never read or write each other's label, birthday or default flag. The
/// columns of the same names on [Wallets] are what the wallet was registered
/// with, never read as the view's properties.
class WalletMembers extends Table {
  @internal
  WalletMembers();

  TextColumn get viewId =>
      text().references(Views, #id, onDelete: KeyAction.cascade)();

  /// A wallet row held by a view cannot be deleted under it.
  TextColumn get walletId => text().references(Wallets, #id)();
  TextColumn get label => text().nullable()();
  TextColumn get birthday => text().nullable()();
  BoolColumn get isDefault => boolean()();

  @override
  Set<Column> get primaryKey => {viewId, walletId};
}

/// An installation-wide receipt stored in [SeedCustodyNetworks] under the
/// empty fingerprint, which no seed can have.
const seedCustodyHistoryReceipt = 'complete-v1';

/// Network evidence from deleted local wallets, retained until their seed
/// is physically deleted.
class SeedCustodyNetworks extends Table {
  @internal
  SeedCustodyNetworks();

  TextColumn get fingerprint => text()();
  TextColumn get network => text()();

  @override
  Set<Column> get primaryKey => {fingerprint, network};
}

/// A physical deletion decided but not yet confirmed: a seed's keystore entry
/// (`seed`, by fingerprint) or a wallet's native store (`wallet_native`, by
/// wallet id and network). Kept until the deletion is confirmed, so an
/// interruption leaves either the data or the intent to finish.
class DeletionIntents extends Table {
  @internal
  DeletionIntents();

  TextColumn get kind => text()();
  TextColumn get identity => text()();

  /// The stored network code of a `wallet_native` intent; empty for a seed.
  TextColumn get network => text()();

  @override
  Set<Column> get primaryKey => {kind, identity, network};

  @override
  List<String> get customConstraints => [
    "CHECK ((kind = 'seed' AND network = '') OR "
        "(kind = 'wallet_native' AND network <> ''))",
  ];
}

@DataClassName('AccessStateRow')
class AccessState extends Table {
  @internal
  AccessState();

  IntColumn get singleton => integer()();
  IntColumn get failedAttempts => integer()();
  IntColumn get lockedUntil => integer().nullable()();
  TextColumn get importReceipt => text()();

  /// The view opened last, so the next opening starts there. A memory, never a
  /// right: it is read only after an authentication and only among the views
  /// that authentication opened.
  TextColumn get lastViewId => text().nullable()();

  /// The boot-clock reading, in milliseconds, from which failed attempts are
  /// forgotten, one per full hour. Null while no attempt is counted.
  IntColumn get decayBootMs => integer().nullable()();

  /// The boot [decayBootMs] was read in.
  TextColumn get decayBootId => text().nullable()();

  /// The wait the last failure earned, in milliseconds, while it is still
  /// owed, and 0 once an unlock followed it or it elapsed. Null only in a
  /// state written before it existed. Forgetting failures with time never
  /// shortens it.
  IntColumn get cooldownMs => integer().nullable()();

  /// The boot-clock reading, in milliseconds, from which [cooldownMs] runs.
  IntColumn get cooldownBootMs => integer().nullable()();

  /// The boot [cooldownBootMs] was read in.
  TextColumn get cooldownBootId => text().nullable()();

  /// Set in the transaction where a second view becomes protected, and never
  /// cleared: from then on a PIN can be changed but not removed.
  BoolColumn get mirageActive => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {singleton};

  @override
  List<String> get customConstraints => [
    'CHECK (singleton = 1)',
    'CHECK (failed_attempts >= 0)',
  ];
}

@DriftDatabase(
  tables: [
    Wallets,
    Derivations,
    Credentials,
    Views,
    ViewMembers,
    WalletMembers,
    DeletionIntents,
    SeedCustodyNetworks,
    AccessState,
  ],
)
final class SecretsDatabase extends $SecretsDatabase {
  @internal
  SecretsDatabase(super.executor);

  @override
  int get schemaVersion => 1;

  /// Creates [table] in a file written before it existed. Only the early v1
  /// adaptation calls it, inside its own transaction.
  @internal
  Future<void> addTable(TableInfo<Table, dynamic> table) =>
      createMigrator().createTable(table);

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (migrator) => transaction(() async {
      // Drift writes user_version outside onCreate. A restart between those
      // commits must keep the tables that already exist.
      for (final table in allTables) {
        await migrator.createTable(table);
      }
    }),
    beforeOpen: (_) => customStatement('PRAGMA foreign_keys = ON'),
  );
}
