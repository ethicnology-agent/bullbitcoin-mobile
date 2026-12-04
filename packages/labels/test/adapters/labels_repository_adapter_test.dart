import 'package:labels/labels_table.drift.dart';
import 'package:labels/labels_table.dart';
import 'package:labels/src/data/drift_labels_repository.dart';
import 'package:labels/src/domain/label_entity.dart';
import 'package:labels/src/domain/label_failure.dart';
import 'package:primitives/primitives.dart';
import 'package:labels/src/domain/new_label.dart';
import 'package:labels/src/domain/primitive/label_type.dart';
import 'package:labels/testing.dart'
    show LabelView, LabelViews, LabelViewsForTesting;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/labels_test_database.dart';

T _ok<T>(Result<T, LabelFailure> result) =>
    (result as Ok<T, LabelFailure>).value;

void main() {
  late LabelsTestDatabase db;
  late DriftLabelsRepository adapter;

  setUp(() {
    db = LabelsTestDatabase(NativeDatabase.memory());
    adapter = DriftLabelsRepository(
      database: db,
      views: LabelViewsForTesting('all'),
    );
  });

  tearDown(() async => db.close());

  group('store', () {
    test('never persists a row when the label fails validation', () async {
      // A transaction reference must be 64 hex chars — this one isn't.
      expect(
        await adapter.store(
          NewLabel(
            type: LabelType.transaction,
            label: 'test',
            reference: 'too-short',
          ),
        ),
        isA<Err<LabelEntity, LabelFailure>>().having(
          (r) => r.failure,
          'failure',
          isA<LabelUnexpectedFailure>(),
        ),
      );
      // In a batch the same rejection names the offending file entry.
      expect(
        await adapter.storeAll<void>([
          NewLabel(
            type: LabelType.transaction,
            label: 'ok',
            reference: 'a' * 64,
          ),
          NewLabel(
            type: LabelType.transaction,
            label: 'test',
            reference: 'too-short',
          ),
        ], then: (_) async => fail('must not run after a rejected batch')),
        isA<Err<void, LabelFailure>>().having(
          (r) => r.failure,
          'failure',
          isA<LabelsFileInvalidEntryFailure>(),
        ),
      );

      final rows = await db.select(db.labelsTable).get();
      expect(
        rows,
        isEmpty,
        reason:
            'a rejected store must never reach the DB — validating before '
            'the insert is the whole point of this fix',
      );
    });

    test('persists a valid label and returns it with its id', () async {
      final stored = _ok(
        await adapter.store(
          NewLabel(
            type: LabelType.transaction,
            label: 'payjoin',
            reference: 'a' * 64,
          ),
        ),
      );

      expect(stored.id, greaterThan(0));
      final rows = await db.select(db.labelsTable).get();
      expect(rows, hasLength(1));
    });
  });

  group('fetchByLabel and fetchById read only the view in use', () {
    test('another view label is invisible by text and by id', () async {
      final views = LabelViewsForTesting('a');
      final scoped = DriftLabelsRepository(database: db, views: views);
      final hidden = _ok(
        await scoped.store(
          NewLabel(
            type: LabelType.transaction,
            label: 'rent',
            reference: 'a' * 64,
          ),
        ),
      );
      views.view = 'b';
      final own = _ok(
        await scoped.store(
          NewLabel(
            type: LabelType.transaction,
            label: 'rent',
            reference: 'b' * 64,
          ),
        ),
      );

      expect(_ok(await scoped.fetchByLabel('rent')).map((label) => label.id), [
        own.id,
      ]);
      expect(_ok(await scoped.fetchById(hidden.id)), isNull);
      expect(_ok(await scoped.fetchById(own.id))?.reference, 'b' * 64);

      views.view = 'a';
      expect(_ok(await scoped.fetchByLabel('rent')).map((label) => label.id), [
        hidden.id,
      ]);
      expect(_ok(await scoped.fetchById(own.id)), isNull);

      // Without a session the repository answers with the failure itself.
      views.view = null;
      final session = isA<Err<Object?, LabelFailure>>().having(
        (r) => r.failure,
        'failure',
        isA<LabelsSessionFailure>(),
      );
      expect(await scoped.fetchByLabel('rent'), session);
      expect(await scoped.fetchById(hidden.id), session);
      expect(await scoped.fetchAll(), session);
      expect(await scoped.trash(hidden.id), session);
      expect(
        await scoped.withAll((labels) async => fail('must not run')),
        session,
      );
    });
  });

  group('the repository is the failure boundary', () {
    test('a storage exception becomes a failure on every path', () async {
      await db.customStatement('DROP TABLE labels');
      final unexpected = isA<Err<Object?, LabelFailure>>().having(
        (r) => r.failure,
        'failure',
        isA<LabelUnexpectedFailure>(),
      );
      final note = NewLabel(
        type: LabelType.transaction,
        label: 'x',
        reference: 'a' * 64,
      );
      expect(await adapter.fetchAll(), unexpected);
      expect(await adapter.fetchByReference('a' * 64), unexpected);
      expect(await adapter.fetchByLabel('x'), unexpected);
      expect(await adapter.fetchById(1), unexpected);
      expect(await adapter.store(note), unexpected);
      expect(await adapter.trash(1), unexpected);
      expect(
        await adapter.storeAll<void>([note], then: (_) async {}),
        unexpected,
      );
      expect(await adapter.withAll((labels) async => labels), unexpected);
    });

    test('a programmer error propagates from every path', () async {
      final note = NewLabel(
        type: LabelType.transaction,
        label: 'x',
        reference: 'a' * 64,
      );
      await expectLater(
        adapter.withAll<void>((_) async => throw StateError('bug')),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        adapter.storeAll<void>([
          note,
        ], then: (_) async => throw StateError('bug')),
        throwsA(isA<StateError>()),
      );
      final broken = DriftLabelsRepository(database: db, views: _BrokenViews());
      for (final call in <Future<Object?> Function()>[
        broken.fetchAll,
        () => broken.fetchByReference('a' * 64),
        () => broken.fetchByLabel('x'),
        () => broken.fetchById(1),
        () => broken.store(note),
        () => broken.trash(1),
        () => broken.storeAll<void>([note], then: (_) async {}),
        () => broken.withAll((labels) async => labels),
      ]) {
        await expectLater(call(), throwsA(isA<StateError>()));
      }
    });
  });

  group('fetchAll / fetchByReference tolerate a corrupt row', () {
    test('a single corrupt row is skipped and logged, not letting it discard '
        'every valid label in the same query', () async {
      // Insert one valid row through the adapter (validated).
      await adapter.store(
        NewLabel(
          type: LabelType.transaction,
          label: 'payjoin',
          reference: 'a' * 64,
        ),
      );

      // Insert a corrupt row directly at the DB level, bypassing
      // LabelEntity's validation (simulates data that predates a
      // validation fix, or any other source of a malformed row).
      await db
          .into(db.labelsTable)
          .insert(
            LabelsTableCompanion.insert(
              viewId: 'all',
              label: 'corrupt',
              reference: 'not-a-valid-64-char-txid',
              type: LabelTypeColumn.tx,
            ),
          );

      final all = _ok(await adapter.fetchAll());
      expect(
        all,
        hasLength(1),
        reason: 'the corrupt row must be dropped, not poison the whole batch',
      );
      expect(all.single.label, 'payjoin');

      final byReference = _ok(await adapter.fetchByReference('a' * 64));
      expect(byReference, hasLength(1));
    });
  });
}

final class _BrokenViews implements LabelViews {
  @override
  LabelView? capture() => throw StateError('bug');
}
