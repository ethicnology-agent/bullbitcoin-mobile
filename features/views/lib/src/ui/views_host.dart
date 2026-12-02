import 'package:flutter/widgets.dart';

/// What the host lends the Mirage screens: the existing backup test flow and,
/// optionally, the trailing part of a wallet row (its balance). The views
/// feature reads neither balances nor backups itself.
final class ViewsHost {
  /// Opens the backup test flow and completes when the user is back on the
  /// calling route, including after a successful test: the host must return
  /// there rather than to its home, so the creation of a view keeps its
  /// state. The screens then read the backups again.
  final Future<void> Function(BuildContext context) onBackUp;

  /// The trailing widget of the row of the wallet [walletId], or null.
  final Widget Function(BuildContext context, String walletId)? walletTrailing;

  const ViewsHost({required this.onBackUp, this.walletTrailing});
}
