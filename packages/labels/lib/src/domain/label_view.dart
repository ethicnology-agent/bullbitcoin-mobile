import 'package:primitives/primitives.dart';

import 'label_failure.dart';
import 'labels_view_scope.dart';

/// The view one labels operation reads and writes, captured when the
/// operation starts. Labels never chooses a view itself: without a captured
/// view the operation fails, it does not fall back to any view.
final class LabelView implements LabelsView {
  /// The opaque id of the view, as the custody inventory names it.
  final String id;
  final bool Function() _isCurrent;

  final Future<Result<bool, LabelFailure>> Function(String) _holdsWallet;

  LabelView(this.id, {required this._isCurrent, required this._holdsWallet});

  @override
  Future<Result<bool, LabelFailure>> holdsWallet(String walletId) =>
      _holdsWallet(walletId);

  /// Whether the session this view was captured in is still the live one. A
  /// lock or a switch to another view makes it false for good.
  @override
  bool get isCurrent => _isCurrent();
}

/// Where Labels asks which view is in use. Composition provides it; Labels
/// asks it once at the start of every operation.
abstract interface class LabelViews {
  /// The view in use now, or null while no session is open.
  LabelView? capture();
}
