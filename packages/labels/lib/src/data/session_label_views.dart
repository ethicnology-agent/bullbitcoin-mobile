import 'package:secrets/storage.dart' show SessionAuthority;

import '../domain/label_view.dart';

/// The view of the foreground session that [SessionAuthority] grants. A
/// captured view stays current until the authority revokes or replaces the
/// grant it was taken from: a lock, a view switch or a new unlock.
///
/// It reads the session token, the narrowest view contract `package:secrets`
/// publishes today. When Secrets publishes an active-view scope, this adapter
/// is the one place to move to it.
final class SessionLabelViews implements LabelViews {
  final SessionAuthority _authority;

  const SessionLabelViews(this._authority);

  @override
  LabelView? capture() {
    final token = _authority.current;
    if (token == null) return null;
    return LabelView(
      token.activeView,
      isCurrent: () => _authority.isCurrent(token),
    );
  }
}
