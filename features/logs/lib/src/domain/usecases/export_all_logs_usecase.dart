import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

import '../logs_failure.dart';
import '../repositories/logs_repository.dart';
import 'check_logs_export_usecase.dart';

final class ExportAllLogsUsecase {
  final LogsRepository _repository;
  final CheckLogsExportUsecase _check;

  const ExportAllLogsUsecase(this._repository, this._check);

  /// Whether the entry may be offered; [execute] decides again.
  Future<bool> available() => _check.execute();

  @useResult
  Future<Result<bool, LogsFailure>> execute() async {
    if (!await _check.execute()) {
      return const Err(LogsExportUnavailableFailure());
    }
    final result = await _repository.read();
    return switch (result) {
      Ok(:final value) => _repository.export(value),
      Err(:final failure) => Err(failure),
    };
  }
}
