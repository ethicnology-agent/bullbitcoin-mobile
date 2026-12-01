import 'package:primitives/primitives.dart';

sealed class LogsFailure extends Failure {
  const LogsFailure([super.logMessage]);
}

final class LogsStorageFailure extends LogsFailure {
  const LogsStorageFailure([super.logMessage]);
}

/// Logs may not leave the device: a PIN protects an installation built with
/// multiple views (R3).
final class LogsExportUnavailableFailure extends LogsFailure {
  const LogsExportUnavailableFailure();
}
