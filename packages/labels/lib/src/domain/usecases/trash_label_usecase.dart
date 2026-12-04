import 'package:bull_logger/bull_logger.dart';
import 'package:labels/src/domain/label_failure.dart';
import 'package:labels/src/domain/labels_repository_port.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

class TrashLabelUsecase {
  final LabelsRepositoryPort _labelRepository;

  TrashLabelUsecase({required this._labelRepository});

  @useResult
  Future<Result<void, LabelFailure>> execute(int id) async {
    final trashed = await _labelRepository.trash(id);
    if (trashed case Err(failure: LabelUnexpectedFailure())) {
      const diagnostic = 'label_trash_failed category=unexpected';
      log.severe(
        message: diagnostic,
        error: Exception(diagnostic),
        trace: StackTrace.current,
      );
    }
    return trashed;
  }
}
