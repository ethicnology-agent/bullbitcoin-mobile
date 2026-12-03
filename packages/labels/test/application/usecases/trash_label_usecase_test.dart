import 'package:primitives/primitives.dart';
import 'package:labels/src/domain/labels_repository_port.dart';
import 'package:labels/src/domain/usecases/trash_label_usecase.dart';
import 'package:labels/src/domain/label_failure.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockLabelsRepository extends Mock implements LabelsRepositoryPort {}

void main() {
  late _MockLabelsRepository repository;
  late TrashLabelUsecase usecase;

  setUp(() {
    repository = _MockLabelsRepository();
    usecase = TrashLabelUsecase(labelRepository: repository);
  });

  group('TrashLabelUsecase', () {
    test('a programmer error propagates', () async {
      when(() => repository.trash(any())).thenThrow(StateError('bug'));
      await expectLater(usecase.execute(42), throwsA(isA<StateError>()));
    });

    test('forwards the repository failure', () async {
      when(() => repository.trash(any()))
          .thenAnswer((_) async => const Err(LabelUnexpectedFailure()));

      final result = await usecase.execute(42);

      expect(result, isA<Err<void, LabelFailure>>());
      expect(
        (result as Err<void, LabelFailure>).failure,
        isA<LabelUnexpectedFailure>(),
      );
    });

    test('returns Ok on success', () async {
      when(() => repository.trash(any()))
          .thenAnswer((_) async => const Ok(null));

      final result = await usecase.execute(42);

      expect(result, isA<Ok<void, LabelFailure>>());
    });
  });
}
