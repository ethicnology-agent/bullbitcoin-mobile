import 'package:primitives/primitives.dart';
import 'package:labels/src/domain/labels_converter_port.dart';
import 'package:labels/src/domain/labels_converter_port_registry.dart';
import 'package:labels/src/domain/labels_repository_port.dart';
import 'package:labels/src/domain/usecases/export_labels_usecase.dart';
import 'package:labels/src/domain/wallet_freeze_port.dart';
import 'package:labels/src/domain/formatted_labels.dart';
import 'package:labels/src/domain/label_failure.dart';
import 'package:labels/src/domain/label_format.dart';

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';
import 'package:mocktail/mocktail.dart';

class _MockRepository extends Mock implements LabelsRepositoryPort {}

class _MockWalletFreeze extends Mock implements WalletFreezePort {}

class _StubConverter implements LabelsConverterPort {
  @override
  FormattedLabels convertTo({
    required format,
    required labels,
    frozen = const [],
  }) => FormattedLabelsBIP329(jsonl: '{"type":"tx"}');

  @override
  convertFrom(FormattedLabels labels) => throw UnimplementedError();

  @override
  int maxImportBytes(format) => throw UnimplementedError();
}

final class _StoresOn implements InstallationWideStores {
  const _StoresOn();

  @override
  Future<bool> off() async => false;

  @override
  Stream<bool> get changes => const Stream.empty();
}

void main() {
  late _MockRepository repository;
  late _MockWalletFreeze walletFreeze;
  late ExportLabelsUsecase usecase;

  setUp(() {
    repository = _MockRepository();
    walletFreeze = _MockWalletFreeze();
    usecase = ExportLabelsUsecase(
      labelRepository: repository,
      converterRegistry: LabelsConverterPortRegistry({
        LabelFormat.bip329: _StubConverter(),
      }),
      walletFreeze: walletFreeze,
      installation: const _StoresOn(),
    );
    when(() => walletFreeze.getAllFrozen()).thenAnswer((_) async => []);
  });

  test('returns the serialized labels', () async {
    when(() => repository.fetchAll()).thenAnswer((_) async => []);

    final result = await usecase.call(LabelFormat.bip329);

    expect((result as Ok<String, LabelFailure>).value, '{"type":"tx"}');
  });

  test('a failed read becomes a typed failure carrying no reason: the reason '
      "quotes the user's own label text", () async {
    when(() => repository.fetchAll())
        .thenThrow(Exception('drift: row "rent to Alice Smith"'));

    final result = await usecase.call(LabelFormat.bip329);

    switch (result) {
      case Ok():
        fail('a failed read must not be reported as an export');
      case Err(:final failure):
        expect(failure, isA<LabelsExportFailure>());
        expect(failure.logMessage, isNull);
        expect(failure.toString(), isNot(contains('Alice Smith')));
    }
  });

  test('a failed freeze read is also contained', () async {
    when(() => repository.fetchAll()).thenAnswer((_) async => []);
    when(() => walletFreeze.getAllFrozen()).thenThrow(Exception('boom'));

    final result = await usecase.call(LabelFormat.bip329);

    expect(result, isA<Err<String, LabelFailure>>());
  });

  group('installation-wide stores (R3)', () {
    late Directory directory;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('labels-export-');
      when(() => repository.fetchAll()).thenAnswer((_) async => []);
    });

    tearDown(() => directory.delete(recursive: true));

    Future<ExportLabelsUsecase> exportFor({required bool protected}) async {
      final opened = await openInventoryForTesting(
        directory,
        protected: protected,
      );
      addTearDown(opened.close);
      return ExportLabelsUsecase(
        labelRepository: repository,
        converterRegistry: LabelsConverterPortRegistry({
          LabelFormat.bip329: _StubConverter(),
        }),
        walletFreeze: walletFreeze,
        installation: opened.inventory.installationWideStores,
      );
    }

    test('without a PIN the export runs in every build', () async {
      final export = await exportFor(protected: false);

      expect(await export.available(), isTrue);
      expect(
        await export.call(LabelFormat.bip329),
        isA<Ok<String, LabelFailure>>(),
      );
    });

    test('a PIN refuses the export, before reading any label, only in a build '
        'with multiple views', () async {
      final export = await exportFor(protected: true);

      expect(await export.available(), !multiViewSupported);
      final result = await export.call(LabelFormat.bip329);
      if (multiViewSupported) {
        expect(
          result,
          isA<Err<String, LabelFailure>>().having(
            (err) => err.failure,
            'failure',
            isA<LabelsExportUnavailableFailure>(),
          ),
        );
        verifyNever(() => repository.fetchAll());
      } else {
        expect(
          result,
          isA<Ok<String, LabelFailure>>(),
          reason: 'a release build keeps the export',
        );
      }
    });
  });
}
