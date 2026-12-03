import 'package:secrets/storage.dart' show ActiveViewScope;

import '../domain/label_failure.dart';
import '../domain/label_view.dart';

/// Adapts the captured Secrets view for label persistence and export.
final class SessionLabelViews implements LabelViews {
  final ActiveViewScope _scope;

  const SessionLabelViews(this._scope);

  @override
  LabelView? capture() {
    final view = _scope.capture();
    if (view == null) return null;
    return LabelView(
      view.id.value,
      isCurrent: () => view.isCurrent,
      holdsWallet: (id) async =>
          (await view.holdsWallet(id))
              .mapErr((_) => const LabelsExportFailure()),
    );
  }
}
