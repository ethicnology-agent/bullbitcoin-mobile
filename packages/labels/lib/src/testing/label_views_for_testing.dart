import 'package:primitives/primitives.dart';

import '../domain/label_view.dart';

/// A view source a test drives. [view] names the view in use, null while
/// locked. Every assignment, even of the same id, is a new session: views
/// captured before it stop being current, as after a lock or a switch.
final class LabelViewsForTesting implements LabelViews {
  String? _view;
  var _generation = 0;

  /// Runs at each capture, after the view was taken: a test can switch the
  /// session there to land a change in the middle of an operation.
  void Function()? onCapture;

  LabelViewsForTesting(this._view);

  String? get view => _view;

  set view(String? id) {
    _view = id;
    _generation++;
  }

  @override
  LabelView? capture() {
    final id = _view;
    if (id == null) return null;
    final generation = _generation;
    final captured = LabelView(
      id,
      holdsWallet: (_) async => const Ok(true),
      isCurrent: () => _view == id && _generation == generation,
    );
    onCapture?.call();
    return captured;
  }
}
