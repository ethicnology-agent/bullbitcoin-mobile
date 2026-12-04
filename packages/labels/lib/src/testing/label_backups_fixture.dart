import 'package:drift/drift.dart' show InsertMode, Value;
import 'package:drift/native.dart';
import 'package:labels/labels_table.dart' show LabelTypeColumn;
import 'package:labels/labels_table.drift.dart';
import 'package:secrets/storage.dart' show defaultViewId;

import '../data/labels_database.dart';
import '../domain/wallet_freeze_port.dart';
import '../public/labels.dart' show LabelBackups, createLabelBackupsForTesting;
import 'label_views_for_testing.dart';

/// The real label backup engine over an in-memory database, for tests of the
/// members that drive it. Wallet ownership of coins is declared with [own].
/// Labels belong to the view in use, [views], which starts on [view].
final class LabelBackupsFixture {
  final LabelBackups backups;
  final LabelViewsForTesting views;
  final LabelsDatabase _database;
  final _Freezes _freezes;

  LabelBackupsFixture._(
    this.backups,
    this.views,
    this._database,
    this._freezes,
  );

  factory LabelBackupsFixture.open({String view = 'all'}) {
    final database = LabelsDatabase(NativeDatabase.memory());
    final freezes = _Freezes(database);
    final views = LabelViewsForTesting(view);
    return LabelBackupsFixture._(
      createLabelBackupsForTesting(
        database: database,
        walletFreeze: freezes,
        views: views,
      ),
      views,
      database,
      freezes,
    );
  }

  String get _view => views.view ?? (throw StateError('No view in use'));

  /// Declares that [walletId] holds the coin, so a freeze of it is accepted.
  /// Runs after each coin is frozen, for a test that acts between two freezes.
  void Function()? get onFreeze => _freezes.onFreeze;
  set onFreeze(void Function()? hook) => _freezes.onFreeze = hook;

  void own(String walletId, String txId, int vout) =>
      (_freezes.owned[walletId] ??= {}).add((txId: txId, vout: vout));

  /// Stores a transaction label attributed to [walletId] in the view in use.
  Future<void> addTransactionLabel({
    required String walletId,
    required String txId,
    required String label,
  }) => _database
      .into(_database.labelsTable)
      .insert(
        LabelsTableCompanion.insert(
          viewId: _view,
          label: label,
          reference: txId,
          type: LabelTypeColumn.tx,
          origin: Value(walletId),
        ),
      );

  /// Freezes a coin of [walletId] as the wallet would have.
  Future<void> freeze(String walletId, String txId, int vout) =>
      _freezes.freeze([(walletId: walletId, txId: txId, vout: vout)]);

  Future<List<({String walletId, String txId, int vout})>> frozen() =>
      _freezes.getAllFrozen();

  /// The labels of the view in use.
  Future<List<({String label, String reference, String? origin})>>
  labels() async {
    final rows = await (_database.select(
      _database.labelsTable,
    )..where((row) => row.viewId.equals(_view))).get();
    return [
      for (final row in rows)
        // A textless `spendable: false` row is a freeze marker, not a label.
        if (!(row.spendable == false && row.label.isEmpty))
          (
            label: row.label,
            reference: row.reference,
            origin: row.origin.isEmpty ? null : row.origin,
          ),
    ];
  }

  Future<void> close() => _database.close();
}

final class _Freezes implements WalletFreezePort {
  final LabelsDatabase _db;
  final owned = <String, Set<({String txId, int vout})>>{};
  void Function()? onFreeze;

  _Freezes(this._db);

  @override
  Future<void> freeze(
    List<({String? walletId, String txId, int vout})> outputs,
  ) async {
    for (final output in outputs) {
      await _db
          .into(_db.labelsTable)
          .insert(
            LabelsTableCompanion.insert(
              viewId: defaultViewId,
              label: '',
              reference: '${output.txId}:${output.vout}',
              type: LabelTypeColumn.output,
              origin: Value(output.walletId ?? ''),
              spendable: const Value(false),
            ),
            mode: InsertMode.insertOrIgnore,
          );
      onFreeze?.call();
    }
  }

  @override
  Future<List<({String walletId, String txId, int vout})>>
  getAllFrozen() async => [
    for (final row in await (_db.select(
      _db.labelsTable,
    )..where((row) => row.spendable.equals(false))).get())
      (
        walletId: row.origin,
        txId: row.reference.split(':').first,
        vout: int.parse(row.reference.split(':')[1]),
      ),
  ];

  @override
  Future<List<({String txId, int vout})>> getOwnedOutpoints({
    required String walletId,
  }) async => owned[walletId]?.toList() ?? [];
}
