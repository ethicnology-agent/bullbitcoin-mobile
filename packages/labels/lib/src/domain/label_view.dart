/// The view one labels operation reads and writes, captured when the
/// operation starts. Labels never chooses a view itself: without a captured
/// view the operation fails, it does not fall back to any view.
final class LabelView {
  /// The opaque id of the view, as the custody inventory names it.
  final String id;
  final bool Function() _isCurrent;

  LabelView(this.id, {required this._isCurrent});

  /// Whether the session this view was captured in is still the live one. A
  /// lock or a switch to another view makes it false for good.
  bool get isCurrent => _isCurrent();
}

/// Where Labels asks which view is in use. Composition provides it; Labels
/// asks it once at the start of every operation.
abstract interface class LabelViews {
  /// The view in use now, or null while no session is open.
  LabelView? capture();
}

/// Thrown inside Labels when no view session is open or when the view an
/// operation captured stopped being the live session before it finished.
/// Mapped to `LabelsSessionFailure` (or a revoked backup) at the boundary.
final class LabelSessionException implements Exception {
  const LabelSessionException();
}
