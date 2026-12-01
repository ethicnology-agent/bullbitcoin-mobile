import 'package:primitives/primitives.dart';
import 'package:bull_logs/src/domain/log_entry.dart';
import 'package:bull_logs/src/domain/repositories/logs_repository.dart';
import 'package:bull_logs/src/domain/logs_failure.dart';
import 'package:meta/meta.dart';

import 'check_logs_export_usecase.dart';

class ExportLogsUsecase {
  final LogsRepository _repository;
  final CheckLogsExportUsecase _check;

  const ExportLogsUsecase(this._repository, this._check);

  /// Whether the entry may be offered; [execute] decides again.
  Future<bool> available() => _check.execute();

  @useResult
  Future<Result<bool, LogsFailure>> execute(List<LogEntry> entries) async {
    if (!await _check.execute()) {
      return const Err(LogsExportUnavailableFailure());
    }
    return _repository.export(entries);
  }
}
