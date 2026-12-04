import 'package:bull_logger/bull_logger.dart';
import 'package:drift/drift.dart';
import 'package:labels/labels_table.dart';
import 'package:labels/labels_table.drift.dart';
import 'package:labels/src/data/label_row_mapper.dart';
import 'package:labels/src/domain/label_entity.dart';
import 'package:labels/src/domain/label_failure.dart';
import 'package:labels/src/domain/label_view.dart';
import 'package:labels/src/domain/labels_repository_port.dart';
import 'package:labels/src/domain/new_label.dart';
import 'package:primitives/primitives.dart';

import 'drift_labels_repository.drift.dart';

/// Labels of the view in use. Each call captures the view once, reads or
/// writes only that view's rows, and returns `Err(LabelsSessionFailure())`
/// when no session is open or when the session changed before the call
/// finished; a write is then rolled back.
///
/// This is the failure boundary of Labels: recoverable exceptions (SQLite,
/// the Drift isolate, invalid label values) become a [LabelFailure] here and
/// carry no reason, since it can quote the user's notes or references.
/// Programmer errors ([Error]) propagate.
@DriftAccessor(tables: [LabelsTable])
class DriftLabelsRepository extends DatabaseAccessor<GeneratedDatabase>
    with $DriftLabelsRepositoryMixin
    implements LabelsRepositoryPort {
  final LabelViews _views;

  DriftLabelsRepository({
    required GeneratedDatabase database,
    required this._views,
  }) : super(database);

  Future<Result<T, LabelFailure>> _read<T>(
    Future<T> Function(String view) read,
  ) async {
    final view = _views.capture();
    if (view == null) return const Err(LabelsSessionFailure());
    try {
      final value = await read(view.id);
      if (!view.isCurrent) return const Err(LabelsSessionFailure());
      return Ok(value);
    } on Exception {
      return const Err(LabelUnexpectedFailure());
    }
  }

  Future<Result<T, LabelFailure>> _write<T>(
    Future<T> Function(String view) write,
  ) async {
    final view = _views.capture();
    if (view == null) return const Err(LabelsSessionFailure());
    return _writeIn(view, write);
  }

  /// [invalid] is the failure of a label value its entity rejects.
  Future<Result<T, LabelFailure>> _writeIn<T>(
    LabelView view,
    Future<T> Function(String view) write, {
    LabelFailure invalid = const LabelUnexpectedFailure(),
  }) async {
    try {
      return Ok(
        await transaction(() async {
          final value = await write(view.id);
          // The last word before the commit: a lock or a view switch rolls
          // the whole write back.
          if (!view.isCurrent) throw const _SessionChanged();
          return value;
        }),
      );
    } on _SessionChanged {
      return const Err(LabelsSessionFailure());
    } on LabelValidationException {
      return Err(invalid);
    } on Exception {
      return const Err(LabelUnexpectedFailure());
    }
  }

  @override
  Future<Result<LabelEntity, LabelFailure>> store(NewLabel newLabel) =>
      _write((view) => storeInView(view, newLabel));

  Future<Result<void, LabelFailure>> storeSystemLabel(
    NewLabel label,
    List<String> destinationViews,
  ) async {
    try {
      await transaction(() async {
        for (final view in destinationViews) {
          await storeInView(view, label);
        }
      });
      return const Ok(null);
    } on Exception {
      return const Err(LabelUnexpectedFailure());
    }
  }

  /// Stores [newLabel] in [view], for a caller that already captured the view
  /// and checks its session before committing.
  Future<LabelEntity> storeInView(String view, NewLabel newLabel) async {
    // Validate BEFORE writing: constructing a LabelEntity is what enforces
    // its invariants (see LabelEntity._validateReference), and it must
    // throw here — before the insert below — or a caller told the store
    // failed has in fact already had its row persisted (the previous shape
    // built the companion from the unvalidated newLabel directly and only
    // constructed a LabelEntity afterwards, purely to shape the return
    // value, by which point the row was already committed).
    LabelEntity(
      id: 0, // unknown before insert; only the validation side effect matters
      type: newLabel.type,
      label: newLabel.label,
      reference: newLabel.reference,
      origin: newLabel.origin,
    );

    final normalized = NewLabel(
      id: newLabel.id,
      type: newLabel.type,
      reference: newLabel.reference,
      label: LabelEntity.sanitizeLabel(newLabel.label),
      origin: newLabel.origin,
    );
    final companion = LabelRowMapper.newLabelEntityToCompanion(
      normalized,
      viewId: view,
    );
    // RETURNING names the row this statement wrote. On an upsert that
    // updates, SQLite's last insert rowid is left over from an earlier
    // insert, possibly another view's label.
    final row = await into(labelsTable).insertReturning(
      companion,
      onConflict: DoUpdate(
        (old) => companion,
        target: [
          labelsTable.viewId,
          labelsTable.label,
          labelsTable.reference,
          labelsTable.type,
          labelsTable.origin,
        ],
      ),
    );

    return LabelEntity(
      id: row.id,
      type: normalized.type,
      label: normalized.label,
      reference: normalized.reference,
      origin: normalized.origin,
    );
  }

  /// Stores every label or none, then runs [then] after the commit under the
  /// same captured view. A label value its entity rejects (a bad txid,
  /// outpoint or xpub in an imported file) is [LabelsFileInvalidEntryFailure].
  /// A session change before [then] finished is [LabelsSessionFailure]; the
  /// labels stay stored. [then] receives the view's check for its own writes.
  @override
  Future<Result<T, LabelFailure>> storeAll<T>(
    List<NewLabel> newLabels, {
    required Future<T> Function(bool Function() isCurrent) then,
  }) async {
    final view = _views.capture();
    if (view == null) return const Err(LabelsSessionFailure());
    final stored = await _writeIn(view, (id) async {
      for (final label in newLabels) {
        await storeInView(id, label);
      }
    }, invalid: const LabelsFileInvalidEntryFailure());
    if (stored case Err(:final failure)) return Err(failure);
    try {
      final value = await then(() => view.isCurrent);
      if (!view.isCurrent) return const Err(LabelsSessionFailure());
      return Ok(value);
    } on Exception {
      return const Err(LabelUnexpectedFailure());
    }
  }

  @override
  Future<Result<List<LabelEntity>, LabelFailure>> fetchByLabel(String label) =>
      _read(
        (view) async => _mapRowsTolerantly(
          await (select(labelsTable)..where(
                (row) => row.viewId.equals(view) & row.label.equals(label),
              ))
              .get(),
        ),
      );

  @override
  Future<Result<List<LabelEntity>, LabelFailure>> fetchByReference(
    String reference,
  ) => _read(
    (view) async => _mapRowsTolerantly(
      await (select(labelsTable)..where(
            (row) => row.viewId.equals(view) & row.reference.equals(reference),
          ))
          .get(),
    ),
  );

  @override
  Future<List<LabelEntity>> fetchByReferenceInEveryView(
    String reference,
  ) async => _mapRowsTolerantly(
    await (select(
      labelsTable,
    )..where((row) => row.reference.equals(reference))).get(),
  );

  @override
  Future<Result<LabelEntity?, LabelFailure>> fetchById(int id) =>
      _read((view) async {
        final row =
            await (select(labelsTable)
                  ..where((row) => row.viewId.equals(view) & row.id.equals(id)))
                .getSingleOrNull();
        // A textless freeze marker is not a user label.
        if (row == null || (row.spendable == false && row.label.isEmpty)) {
          return null;
        }
        return LabelRowMapper.toLabelEntity(row);
      });

  /// Removes the label [id] of the view in use. An id that names no label of
  /// this view, whether absent or another view's, changes nothing and
  /// succeeds the same way. A freeze the row carried is never lifted: deleting
  /// the text leaves a blank marker of the same view and attribution.
  @override
  Future<Result<void, LabelFailure>> trash(int id) => _write((view) async {
    final row =
        await (select(labelsTable)
              ..where((row) => row.viewId.equals(view) & row.id.equals(id)))
            .getSingleOrNull();
    if (row == null) return;
    // A textless freeze marker is not a user label: trashing it is a no-op.
    if (row.spendable == false && row.label.isEmpty) return;
    if (row.spendable == false) {
      // The flag is a user freeze, which a label deletion must never lift:
      // the text goes, the freeze stays as a blank marker of the same
      // attribution.
      await into(labelsTable).insert(
        LabelsTableCompanion.insert(
          viewId: view,
          label: '',
          reference: row.reference,
          type: row.type,
          origin: Value(row.origin),
          spendable: const Value(false),
        ),
        onConflict: DoUpdate(
          (old) => const LabelsTableCompanion(spendable: Value(false)),
          target: [
            labelsTable.viewId,
            labelsTable.label,
            labelsTable.reference,
            labelsTable.type,
            labelsTable.origin,
          ],
        ),
      );
    }
    await (delete(labelsTable)..where((row) => row.id.equals(id))).go();
  });

  @override
  Future<Result<T, LabelFailure>> withAll<T>(
    Future<T> Function(List<LabelEntity> labels) use,
  ) => _read((view) async => use(await _all(view)));

  @override
  Future<Result<List<LabelEntity>, LabelFailure>> fetchAll() => _read(_all);

  Future<List<LabelEntity>> _all(String view) async => _mapRowsTolerantly(
    await (select(labelsTable)..where((row) => row.viewId.equals(view))).get(),
  );

  /// Maps each row independently and drops (with a log) any row that fails
  /// [LabelEntity]'s validation, instead of letting `.map().toList()`
  /// propagate the first bad row's exception and discard every valid label
  /// in the same query. Every fetch method here feeds every label lookup in
  /// the app (including the wallet transaction list's per-input/output
  /// label enrichment), so one corrupt row used to silently blank out label
  /// data everywhere it was read.
  List<LabelEntity> _mapRowsTolerantly(List<LabelRow> rows) {
    final entities = <LabelEntity>[];
    for (final row in rows) {
      // A textless `spendable: false` row is a freeze marker, not an
      // annotation. A frozen row that carries text stays a visible label.
      if (row.spendable == false && row.label.isEmpty) continue;
      try {
        entities.add(LabelRowMapper.toLabelEntity(row));
      } on Exception catch (e) {
        log.warning(
          'Skipping corrupt label row id=${row.id}: failed to map to a '
          'LabelEntity',
          error: e,
        );
      }
    }
    return entities;
  }
}

final class _SessionChanged implements Exception {
  const _SessionChanged();
}
