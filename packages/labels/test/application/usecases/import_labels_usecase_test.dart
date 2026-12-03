import 'dart:convert';

import 'package:primitives/primitives.dart';
import 'package:labels/src/domain/labels_converter_port.dart';
import 'package:labels/src/domain/labels_repository_port.dart';
import 'package:labels/src/domain/usecases/import_labels_usecase.dart';
import 'package:labels/src/domain/wallet_freeze_port.dart';
import 'package:labels/src/domain/decoded_labels.dart';
import 'package:labels/src/domain/formatted_labels.dart';
import 'package:labels/src/domain/label_failure.dart';
import 'package:labels/src/domain/primitive/label_system.dart';
import 'package:labels/src/data/bip329_codec.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockRepository extends Mock implements LabelsRepositoryPort {}

class _MockWalletFreeze extends Mock implements WalletFreezePort {}

/// The real codec: these tests are about which *reason* survives the trip to
/// the caller, and stubbing the converter would skip the mapping under test.
class _RealCodecConverter implements LabelsConverterPort {
  final _codec = Bip329LabelsCodec();

  @override
  DecodedLabels convertFrom(FormattedLabels labels) =>
      _codec.decode((labels as FormattedLabelsBIP329).jsonl);

  @override
  FormattedLabels convertTo({
    required format,
    required labels,
    frozen = const [],
  }) => throw UnimplementedError();

  @override
  int maxImportBytes(format) => Bip329LabelsCodec.maxImportBytes;
}

String _validLine() =>
    jsonEncode({'type': 'tx', 'ref': 'a' * 64, 'label': 'coffee'});

void main() {
  late ImportLabelsUsecase usecase;
  late _MockRepository repository;
  late _MockWalletFreeze walletFreeze;

  setUp(() {
    repository = _MockRepository();
    walletFreeze = _MockWalletFreeze();
    usecase = ImportLabelsUsecase(
      labelRepository: repository,
      labelConverter: _RealCodecConverter(),
      walletFreeze: walletFreeze,
    );
    when(
      () => repository.storeAll<Result<int, LabelFailure>>(
        any(),
        then: any(named: 'then'),
      ),
    ).thenAnswer(
      (invocation) async => Ok(
        await (invocation.namedArguments[#then]
            as Future<Result<int, LabelFailure>> Function(bool Function()))(
          () => true,
        ),
      ),
    );
  });

  Future<Result<int, LabelFailure>> import(String jsonl) =>
      usecase.call(FormattedLabelsBIP329(jsonl: jsonl));

  test('imports a valid file', () async {
    final result = await import(_validLine());

    expect((result as Ok<int, LabelFailure>).value, 1);
  });

  // Each of these used to be a bare `throw 'string'` that the cubit turned
  // into LabelUnexpectedFailure — so a wrong file, a huge file and an empty
  // file all told the user "Oops something went wrong" and nothing else.
  group('a bad file says which way it is bad', () {
    test('too large', () async {
      final huge = 'x' * (Bip329LabelsCodec.maxImportBytes + 1);

      final result = await import(huge);

      switch (result) {
        case Ok():
          fail('an oversized file must not be reported as imported');
        case Err(:final failure):
          expect(failure, isA<LabelsFileTooLargeFailure>());
          expect(
            (failure as LabelsFileTooLargeFailure).maxBytes,
            Bip329LabelsCodec.maxImportBytes,
          );
      }
    });

    test('too large is measured in bytes, not UTF-16 code units: a file of '
        'non-ASCII labels used to slip past the stated limit', () async {
      // Just under the limit in code units, comfortably over it in UTF-8.
      final multibyte = '\u00e9' * (Bip329LabelsCodec.maxImportBytes - 10);

      final result = await import(multibyte);

      expect(
        (result as Err<int, LabelFailure>).failure,
        isA<LabelsFileTooLargeFailure>(),
      );
    });

    test('not a BIP-329 file', () async {
      final result = await import('this is not json at all');

      expect(
        (result as Err<int, LabelFailure>).failure,
        isA<LabelsFileUnreadableFailure>(),
      );
    });

    test('names the app reserves are skipped, not rejected', () async {
      // The app exports its own markers, so its export must import back: the
      // marker is ignored and nothing is reported as imported.
      final reserved = jsonEncode({
        'type': 'tx',
        'ref': 'a' * 64,
        'label': LabelSystem.payjoin.label,
      });

      final result = await import(reserved);

      expect((result as Ok<int, LabelFailure>).value, 0);
    });

    test('carries an entry the app cannot accept', () async {
      // A bad ref survives decode() — the codec does not validate references
      // — and is rejected by LabelEntity inside the repository, which throws
      // LabelValidationException. That is not a LabelsImportException, so it
      // used to fall past the typed handler into the catch-all and read
      // "Oops something went wrong".
      when(
        () => repository.storeAll<Result<int, LabelFailure>>(
          any(),
          then: any(named: 'then'),
        ),
      ).thenAnswer((_) async => const Err(LabelsFileInvalidEntryFailure()));

      final result = await import(_validLine());

      switch (result) {
        case Ok():
          fail('an invalid reference must not be reported as imported');
        case Err(:final failure):
          expect(failure, isA<LabelsFileInvalidEntryFailure>());
          expect(failure, isNot(isA<LabelUnexpectedFailure>()));
          // The exception names the offending reference, which can be an
          // xpub. It is logged, never carried.
          expect(failure.logMessage, isNull);
      }
    });

    test('parses but holds no labels', () async {
      final result = await import('');

      // An empty string is rejected before parsing on some codec paths and
      // after on others; either way it must be its own answer, not the
      // catch-all.
      final failure = (result as Err<int, LabelFailure>).failure;
      expect(
        failure,
        anyOf(
          isA<LabelsFileUnreadableFailure>(),
          isA<LabelsFileEmptyFailure>(),
        ),
      );
      expect(failure, isNot(isA<LabelUnexpectedFailure>()));
    });
  });

  test('a freeze failure after the labels committed says the labels were '
      'stored and the freezes were not', () async {
    when(() => walletFreeze.getOwnedOutpoints(walletId: any(named: 'walletId')))
        .thenThrow(Exception('wallet unavailable'));
    final file = [
      _validLine(),
      jsonEncode({
        'type': 'output',
        'ref': '${'b' * 64}:0',
        'label': '',
        'origin': '[aabbccdd/84h/0h/0h]',
        'spendable': false,
      }),
    ].join('\n');

    final result = await usecase.call(
      FormattedLabelsBIP329(jsonl: file),
      importFreezes: true,
    );

    expect(
      result,
      isA<Err<int, LabelFailure>>().having(
        (r) => r.failure,
        'failure',
        isA<LabelsFreezesNotAppliedFailure>().having(
          (f) => f.labelsStored,
          'labels stored',
          1,
        ),
      ),
    );
    // The labels stay committed.
    verify(
      () => repository.storeAll<Result<int, LabelFailure>>(
        any(),
        then: any(named: 'then'),
      ),
    ).called(1);
    verifyNever(() => walletFreeze.freeze(any()));
  });

  group('a programmer error propagates instead of becoming a failure', () {
    test('from the store', () async {
      when(
        () => repository.storeAll<Result<int, LabelFailure>>(
          any(),
          then: any(named: 'then'),
        ),
      ).thenThrow(StateError('broken invariant'));

      await expectLater(import(_validLine()), throwsA(isA<StateError>()));
    });

    test('from the freezes, after the labels were stored', () async {
      when(
        () => walletFreeze.getOwnedOutpoints(walletId: any(named: 'walletId')),
      ).thenThrow(StateError('broken invariant'));
      final file = [
        _validLine(),
        jsonEncode({
          'type': 'output',
          'ref': '${'b' * 64}:0',
          'label': '',
          'origin': '[aabbccdd/84h/0h/0h]',
          'spendable': false,
        }),
      ].join('\n');

      await expectLater(
        usecase.call(FormattedLabelsBIP329(jsonl: file), importFreezes: true),
        throwsA(isA<StateError>()),
      );
    });
  });

  test('a store failure is the catch-all, and carries no reason: the label '
      'content is the user\'s own words', () async {
    when(
      () => repository.storeAll<Result<int, LabelFailure>>(
        any(),
        then: any(named: 'then'),
      ),
    ).thenAnswer((_) async => const Err(LabelUnexpectedFailure()));

    final result = await import(_validLine());

    switch (result) {
      case Ok():
        fail('a failed store must not be reported as imported');
      case Err(:final failure):
        expect(failure, isA<LabelUnexpectedFailure>());
        expect(failure.logMessage, isNull);
    }
  });
}
