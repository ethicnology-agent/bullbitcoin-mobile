import 'package:bull_logger/bull_logger.dart';
import 'package:labels/src/domain/application_label.dart';
import 'package:labels/src/domain/label_failure.dart';
import 'package:labels/src/domain/labels_repository_port.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

class FetchLabelsUsecase {
  final LabelsRepositoryPort _labelRepository;

  FetchLabelsUsecase(this._labelRepository);

  @useResult
  Future<Result<List<ApplicationLabel>, LabelFailure>> execute({
    String? reference,
  }) async {
    final labels = reference == null
        ? await _labelRepository.fetchAll()
        : await _labelRepository.fetchByReference(reference);
    if (labels case Err(failure: LabelUnexpectedFailure())) {
      // A fixed diagnostic: transaction IDs, addresses and xpubs stay out.
      const diagnostic = 'label_fetch_failed category=unexpected';
      log.severe(
        message: diagnostic,
        error: Exception(diagnostic),
        trace: StackTrace.current,
      );
    }
    return labels.map(
      (labels) => labels.map(ApplicationLabel.fromEntity).toList(),
    );
  }
}
