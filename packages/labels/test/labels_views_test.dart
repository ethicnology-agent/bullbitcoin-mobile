import 'dart:async';

import 'package:bull_payjoin/bull_payjoin.dart' show PayjoinLabelsPort;
import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:labels/backup.dart';
import 'package:labels/labels.dart';
import 'package:labels/setup.dart';
import 'package:labels/src/data/bip329_codec.dart';
import 'package:labels/src/data/drift_labels_repository.dart';
import 'package:labels/src/data/labels_converter_adapter.dart';
import 'package:labels/src/domain/formatted_labels.dart';
import 'package:labels/src/domain/usecases/import_labels_usecase.dart';
import 'package:labels/src/domain/wallet_freeze_port.dart';
import 'package:labels/testing.dart';
import 'package:primitives/primitives.dart';
import 'package:sync/sync.dart';
import 'package:secrets/custody.dart' show CustodyLock;

import 'support/labels_test_database.dart';

const _wallet = 'wpkh([aabbccdd/84h/0h/0h])';
final _tx = 'a' * 64;
final _otherTx = 'b' * 64;

void main() {
  late LabelsTestDatabase database;
  late LabelViewsForTesting views;
  late Labels labels;
  void Function()? onFreezeRead;

  setUp(() {
    database = LabelsTestDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    views = LabelViewsForTesting('a');
    onFreezeRead = null;
    labels = createLabelsForTesting(
      database: database,
      listAttributedFreezes: () async {
        onFreezeRead?.call();
        return const Ok([]);
      },
      freezeAttributedOutpoints: (_) => fail('Unexpected freeze'),
      openWallet: (_) async => throw StateError('Wallet must remain lazy'),
      views: views,
    );
  });

  Future<Label> stored(NewLabel label) async =>
      (await labels.store(label) as Ok<Label, LabelFailure>).value;

  Future<List<Label>> fetched({String? reference}) async => (await labels.fetch(
    reference: reference,
  ) as Ok<List<Label>, LabelFailure>).value;

  Future<List<String>> rowsOf(String view) async => [
    for (final row
        in await database
            .customSelect(
              'SELECT label FROM labels WHERE view_id = ? ORDER BY label',
              variables: [Variable<String>(view)],
            )
            .get())
      row.read<String>('label'),
  ];

  test(
    'a locked Payjoin system write reaches only the wallet holders',
    () async {
      final services = GetIt.asNewInstance();
      addTearDown(services.reset);
      setupLabels(
        services,
        labels,
        systemLabelDestinations: (walletId) async {
          expect(walletId, _wallet);
          return const Ok(['a', 'c']);
        },
      );
      views.view = null;
      await services<PayjoinLabelsPort>().labelTransaction(
        walletId: _wallet,
        transactionId: _tx,
      );
      for (final id in ['a', 'c']) {
        views.view = id;
        expect((await fetched(reference: _tx)).single.origin, _wallet);
      }
      views.view = 'b';
      expect(await fetched(reference: _tx), isEmpty);
    },
  );

  test('a system write waits for a concurrent ownership change', () async {
    final services = GetIt.asNewInstance();
    addTearDown(services.reset);
    var destination = 'a';
    var read = false;
    setupLabels(
      services,
      labels,
      systemLabelDestinations: (_) async {
        read = true;
        return Ok([destination]);
      },
    );
    final entered = Completer<void>();
    final release = Completer<void>();
    final change = CustodyLock.run(() async {
      entered.complete();
      await release.future;
      destination = 'b';
    });
    await entered.future;
    final writing = services<PayjoinLabelsPort>().labelTransaction(
      walletId: _wallet,
      transactionId: _tx,
    );
    try {
      await Future<void>.delayed(Duration.zero);
      expect(read, isFalse);
    } finally {
      release.complete();
      await change;
      await writing;
    }
    expect(await rowsOf('a'), isEmpty);
    expect(await rowsOf('b'), isNotEmpty);
  });

  group('every operation reads and writes only the view in use', () {
    test('fetch, lookup and suggestions show only the view labels', () async {
      await stored(NewLabel.addr(address: 'bc1qa', label: 'hidden'));
      await stored(NewLabel.tx(transactionId: _tx, label: 'hidden tx'));
      views.view = 'b';
      expect(await fetched(), isEmpty);
      expect(await fetched(reference: 'bc1qa'), isEmpty);
      expect(
        (await labels.suggestions() as Ok<Set<String>, LabelFailure>).value,
        isEmpty,
      );

      await stored(NewLabel.addr(address: 'bc1qa', label: 'decoy'));
      expect((await fetched()).map((label) => label.label), ['decoy']);
      expect(
        (await labels.suggestions(
          type: LabelType.address,
        ) as Ok<Set<String>, LabelFailure>).value,
        {'decoy'},
      );
      views.view = 'a';
      expect(
        (await fetched()).map((label) => label.label),
        unorderedEquals(['hidden', 'hidden tx']),
      );
    });

    test('the same note on the same reference exists once per view', () async {
      final first = await stored(
        NewLabel.tx(transactionId: _tx, label: 'rent', origin: _wallet),
      );
      views.view = 'b';
      final second = await stored(
        NewLabel.tx(transactionId: _tx, label: 'rent', origin: 'other'),
      );
      expect(second.id, isNot(first.id));
      expect(await rowsOf('a'), ['rent']);
      expect(await rowsOf('b'), ['rent']);
      views.view = 'a';
      expect((await fetched()).single.origin, _wallet);
    });

    test('storing an existing note again returns its own id, never the id '
        'another view wrote last', () async {
      final note = NewLabel.tx(transactionId: _tx, label: 'rent');
      final first = await stored(note);
      views.view = 'b';
      final other = await stored(note);
      expect(other.id, isNot(first.id));
      views.view = 'a';
      final again = await stored(note);
      expect(again.id, first.id);
      expect(await labels.trash(again.id), isA<Ok<void, LabelFailure>>());
      expect(await rowsOf('a'), isEmpty);
      expect(await rowsOf('b'), ['rent']);
    });

    test('trash of another view label succeeds unchanged, like an absent '
        'id', () async {
      final hidden = await stored(NewLabel.tx(transactionId: _tx, label: 'x'));
      views.view = 'b';
      final own = await stored(NewLabel.tx(transactionId: _tx, label: 'y'));

      final foreign = await labels.trash(hidden.id);
      final absent = await labels.trash(hidden.id + own.id + 100);
      expect(foreign, isA<Ok<void, LabelFailure>>());
      expect(absent, isA<Ok<void, LabelFailure>>());
      expect(await rowsOf('a'), ['x']);

      expect(await labels.trash(own.id), isA<Ok<void, LabelFailure>>());
      expect(await rowsOf('b'), isEmpty);
      expect(await rowsOf('a'), ['x']);
    });

    test('BIP-329 export and import stay in the view', () async {
      await stored(NewLabel.tx(transactionId: _tx, label: 'hidden'));
      views.view = 'b';
      await stored(NewLabel.tx(transactionId: _otherTx, label: 'decoy'));

      final exported = (await labels.exportLabels(
        LabelFormat.bip329,
      ) as Ok<String, LabelFailure>).value;
      expect(exported, contains('decoy'));
      expect(exported, isNot(contains('hidden')));
      expect(exported, isNot(contains(_tx)));

      views.view = 'c';
      expect(
        await labels.importLabels(exported, LabelFormat.bip329),
        isA<Ok<int, LabelFailure>>().having((r) => r.value, 'count', 1),
      );
      expect(await rowsOf('c'), ['decoy']);
      expect(await rowsOf('a'), ['hidden']);
      expect(await rowsOf('b'), ['decoy']);
    });
  });

  group('without a session nothing is read or written', () {
    setUp(() => views.view = null);

    test('every operation fails with a session failure', () async {
      final failures = [
        await labels.fetch(),
        await labels.fetch(reference: _tx),
        await labels.suggestions(),
        await labels.store(NewLabel.tx(transactionId: _tx, label: 'x')),
        await labels.trash(1),
        await labels.exportLabels(LabelFormat.bip329),
        await labels.importLabels(
          '{"type":"tx","ref":"$_tx","label":"x"}',
          LabelFormat.bip329,
        ),
      ];
      for (final result in failures) {
        expect(
          result,
          isA<Err<Object?, LabelFailure>>().having(
            (r) => r.failure,
            'failure',
            isA<LabelsSessionFailure>(),
          ),
        );
      }
      expect(await database.customSelect('SELECT 1 FROM labels').get(), []);
    });

    test('address reservation still sees every view', () async {
      views.view = 'hidden';
      await stored(
        NewLabel.addr(
          address: 'bc1qreserved',
          label: LabelSystem.payjoin.label,
          origin: _wallet,
        ),
      );
      views.view = null;
      final services = GetIt.asNewInstance();
      addTearDown(services.reset);
      setupLabels(services, labels);
      expect(
        await services<ReservedAddressPort>().isReserved(
          WalletKey(id: 'decoy', network: BitcoinNetwork.mainnet),
          'bc1qreserved',
        ),
        isA<Ok<bool, SyncFailure>>().having((r) => r.value, 'reserved', true),
      );
    });
  });

  group('a session change during an operation discards it', () {
    test(
      'an import whose view changed during its freeze step writes no '
      'freeze and reports the session failure; its labels stay stored',
      () async {
        final freezes = _SwitchingFreezes(
          () => views.view = 'b',
          held: {(txId: _otherTx, vout: 0)},
        );
        final usecase = ImportLabelsUsecase(
          labelRepository: DriftLabelsRepository(
            database: database,
            views: views,
          ),
          labelConverter: LabelsConverterAdapter(Bip329LabelsCodec()),
          walletFreeze: freezes,
        );
        final file = [
          '{"type":"tx","ref":"$_tx","label":"imported"}',
          '{"type":"output","ref":"$_otherTx:0","label":"",'
              '"origin":"[aabbccdd/84h/0h/0h]","spendable":false}',
        ].join('\n');

        expect(
          await usecase.call(
            FormattedLabelsBIP329(jsonl: file),
            importFreezes: true,
          ),
          isA<Err<int, LabelFailure>>().having(
            (r) => r.failure,
            'failure',
            isA<LabelsSessionFailure>(),
          ),
        );
        expect(freezes.asked, isTrue);
        // The outpoint is held by the wallet, so only the switch kept it out.
        expect(freezes.written, isEmpty);
        expect(await rowsOf('a'), ['imported']);
      },
    );

    test('an export refuses labels once the view changed while freezes '
        'were read', () async {
      await stored(NewLabel.tx(transactionId: _tx, label: 'hidden'));
      onFreezeRead = () => views.view = 'b';
      expect(
        await labels.exportLabels(LabelFormat.bip329),
        isA<Err<String, LabelFailure>>().having(
          (r) => r.failure,
          'failure',
          isA<LabelsSessionFailure>(),
        ),
      );
    });

    test('a write is rolled back', () async {
      views.onCapture = () => views.view = 'b';
      final result = await labels.store(
        NewLabel.tx(transactionId: _tx, label: 'late'),
      );
      expect(
        result,
        isA<Err<Label, LabelFailure>>().having(
          (r) => r.failure,
          'failure',
          isA<LabelsSessionFailure>(),
        ),
      );
      views.onCapture = () => views.view = 'a';
      expect(
        await labels.importLabels(
          '{"type":"tx","ref":"$_tx","label":"imported"}',
          LabelFormat.bip329,
        ),
        isA<Err<int, LabelFailure>>(),
      );
      views.onCapture = null;
      expect(await database.customSelect('SELECT 1 FROM labels').get(), []);
    });

    test('a read is not published and a trash is not kept', () async {
      final label = await stored(NewLabel.tx(transactionId: _tx, label: 'x'));
      views.onCapture = () => views.view = 'a';
      expect(
        await labels.fetch(),
        isA<Err<List<Label>, LabelFailure>>().having(
          (r) => r.failure,
          'failure',
          isA<LabelsSessionFailure>(),
        ),
      );
      expect(
        await labels.trash(label.id),
        isA<Err<void, LabelFailure>>().having(
          (r) => r.failure,
          'failure',
          isA<LabelsSessionFailure>(),
        ),
      );
      views.onCapture = null;
      expect(await rowsOf('a'), ['x']);
    });
  });

  group('metadata backups', () {
    final scope = LabelBackupScope(
      groupId: 'group',
      bitcoinWalletIds: [_wallet],
      liquidWalletIds: const [],
      allWalletIds: [_wallet],
    );

    Future<void> label(String text, {String ref = ''}) async {
      await stored(
        NewLabel.tx(
          transactionId: ref.isEmpty ? _tx : ref,
          label: text,
          origin: _wallet,
        ),
      );
    }

    test('capture and restore never cross views', () async {
      await label('hidden');
      views.view = 'b';
      await label('decoy', ref: _otherTx);

      final snapshot = (await labels.backup.capture(
        scope,
      ) as Ok<LabelsSnapshot, LabelFailure>).value;
      expect(snapshot.records.map((r) => r.label), ['decoy']);

      views.view = 'c';
      final incoming = LabelsSnapshot(
        records: [
          ...snapshot.records,
          BackupLabelRecord(
            chain: BackupLabelChain.bitcoin,
            type: BackupLabelType.tx,
            ref: _tx,
            label: 'restored',
            walletId: _wallet,
          ),
        ],
        unattributedCount: 0,
        skippedCount: 0,
      );
      final plan = (await labels.backup.preview(
        scope,
        incoming,
      ) as Ok<MergePlan, LabelFailure>).value;
      // The hidden view's label on the same reference is no conflict here.
      expect(plan.conflicts, isEmpty);
      expect(plan.additions, hasLength(2));
      expect(
        await labels.backup.apply(scope, plan, MergeChoices({})),
        isA<Ok<ApplyReport, LabelFailure>>().having(
          (r) => r.value.labelsApplied,
          'applied',
          2,
        ),
      );
      expect(await rowsOf('c'), ['decoy', 'restored']);
      expect(await rowsOf('a'), ['hidden']);
      expect(await rowsOf('b'), ['decoy']);
    });

    test('a plan previewed in one view never applies in another', () async {
      final incoming = LabelsSnapshot(
        records: [
          BackupLabelRecord(
            chain: BackupLabelChain.bitcoin,
            type: BackupLabelType.tx,
            ref: _tx,
            label: 'restored',
            walletId: _wallet,
          ),
        ],
        unattributedCount: 0,
        skippedCount: 0,
      );
      final plan = (await labels.backup.preview(
        scope,
        incoming,
      ) as Ok<MergePlan, LabelFailure>).value;
      views.view = 'b';
      expect(
        await labels.backup.apply(scope, plan, MergeChoices({})),
        isA<Err<ApplyReport, LabelFailure>>().having(
          (r) => r.failure,
          'failure',
          isA<LabelBackupStalePlanFailure>(),
        ),
      );
      expect(await database.customSelect('SELECT 1 FROM labels').get(), []);
    });

    test(
      'no session or a session change revokes every backup operation',
      () async {
        await label('hidden');
        final empty = LabelsSnapshot(
          records: const [],
          unattributedCount: 0,
          skippedCount: 0,
        );
        final plan = (await labels.backup.preview(
          scope,
          empty,
        ) as Ok<MergePlan, LabelFailure>).value;
        Matcher revoked<T>() => isA<Err<T, LabelFailure>>().having(
          (r) => r.failure,
          'failure',
          isA<LabelBackupRevokedFailure>(),
        );

        views.view = null;
        expect(await labels.backup.capture(scope), revoked<LabelsSnapshot>());
        expect(await labels.backup.preview(scope, empty), revoked<MergePlan>());
        expect(
          await labels.backup.apply(scope, plan, MergeChoices({})),
          revoked<ApplyReport>(),
        );

        views.view = 'a';
        views.onCapture = () => views.view = 'a';
        expect(await labels.backup.capture(scope), revoked<LabelsSnapshot>());
        expect(await labels.backup.preview(scope, empty), revoked<MergePlan>());
        final restoring = LabelsSnapshot(
          records: [
            BackupLabelRecord(
              chain: BackupLabelChain.bitcoin,
              type: BackupLabelType.tx,
              ref: _otherTx,
              label: 'restored',
              walletId: _wallet,
            ),
          ],
          unattributedCount: 0,
          skippedCount: 0,
        );
        views.onCapture = null;
        final writing = (await labels.backup.preview(
          scope,
          restoring,
        ) as Ok<MergePlan, LabelFailure>).value;
        views.onCapture = () => views.view = 'a';
        expect(
          await labels.backup.apply(scope, writing, MergeChoices({})),
          revoked<ApplyReport>(),
        );
        views.onCapture = null;
        expect(await rowsOf('a'), ['hidden']);
      },
    );
  });
}

/// Holds [held] for every wallet, switches the session during the ownership
/// check and records every freeze written.
final class _SwitchingFreezes implements WalletFreezePort {
  final void Function() _switch;
  final Set<({String txId, int vout})> held;
  final written = <({String? walletId, String txId, int vout})>[];
  var asked = false;

  _SwitchingFreezes(this._switch, {required this.held});

  @override
  Future<void> freeze(
    List<({String? walletId, String txId, int vout})> outputs,
  ) async => written.addAll(outputs);

  @override
  Future<List<({String walletId, String txId, int vout})>>
  getAllFrozen() async => [];

  @override
  Future<List<({String txId, int vout})>> getOwnedOutpoints({
    required String walletId,
  }) async {
    asked = true;
    _switch();
    return held.toList();
  }
}
