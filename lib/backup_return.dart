import 'package:flutter/widgets.dart';

/// Brings the user back to the screen that opened the backup test.
///
/// A successful backup test normally ends on the wallet home. A flow that
/// opens the test as one of its steps, such as the creation of a view in
/// Mirage, opens it through [open]; success then pops back to that flow's
/// route instead, so the flow keeps its state and [open] completes there.
final class BackupReturn {
  Route<Object?>? _origin;

  /// Opens the backup test with [openFlow] from [context]'s route and
  /// completes once the user is back on it.
  Future<void> open(
    BuildContext context,
    Future<void> Function(BuildContext context) openFlow,
  ) async {
    final origin = ModalRoute.of(context);
    _origin = origin;
    try {
      await openFlow(context);
    } finally {
      if (identical(_origin, origin)) _origin = null;
    }
  }

  /// After a successful test: pops back to the route that opened it and
  /// returns true, or returns false when no flow is waiting for it.
  bool returnToOrigin() {
    final origin = _origin;
    final navigator = origin?.navigator;
    if (origin == null || navigator == null || !origin.isActive) return false;
    navigator.popUntil((route) => route == origin);
    return true;
  }
}
