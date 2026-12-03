import 'package:primitives/primitives.dart';
import 'package:labels/src/domain/labels_converter_port.dart';
import 'package:labels/src/domain/labels_converter_port_registry.dart';
import 'package:labels/src/domain/labels_repository_port.dart';
import 'package:labels/src/domain/usecases/export_labels_usecase.dart';
import 'package:labels/src/domain/wallet_freeze_port.dart';
import 'package:labels/src/domain/formatted_labels.dart';
import 'package:labels/src/domain/label_failure.dart';
import 'package:labels/src/domain/label_entity.dart';
import 'package:labels/src/domain/label_format.dart';
import 'package:flutter_test/flutter_test.dart';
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
    );
    when(() => walletFreeze.getAllFrozen()).thenAnswer((_) async => []);
  });

  void givenLabels(List<LabelEntity> labels) =>
      when(() => repository.withAll<Result<String, LabelFailure>>(any()))
          .thenAnswer(
            (invocation) async => Ok(
              await (invocation.positionalArguments.single
                  as Future<Result<String, LabelFailure>> Function(
                    List<LabelEntity>,
                  ))(labels),
            ),
          );

  test('returns the serialized labels', () async {
    givenLabels([]);

    final result = await usecase.call(LabelFormat.bip329);

    expect((result as Ok<String, LabelFailure>).value, '{"type":"tx"}');
  });

  test('a failed read becomes a typed failure carrying no reason: the reason '
      "quotes the user's own label text", () async {
    when(() => repository.withAll<Result<String, LabelFailure>>(any()))
        .thenAnswer((_) async => const Err(LabelUnexpectedFailure()));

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

  test('a programmer error propagates from the freeze read', () async {
    givenLabels([]);
    when(() => walletFreeze.getAllFrozen()).thenThrow(StateError('bug'));

    await expectLater(
      usecase.call(LabelFormat.bip329),
      throwsA(isA<StateError>()),
    );
  });

  test('a failed freeze read is also contained', () async {
    givenLabels([]);
    when(() => walletFreeze.getAllFrozen()).thenThrow(Exception('boom'));

    final result = await usecase.call(LabelFormat.bip329);

    expect(result, isA<Err<String, LabelFailure>>());
  });
}
