import 'package:flutter/widgets.dart';

/// What the host lends the Mirage screens: the existing backup test flow and
/// the trailing part of a wallet row (its balance), each optional. The views
/// feature reads neither balances nor backups itself.
final class ViewsHost {
  /// Opens the backup test flow; the screens read the backups again when it
  /// returns. Without it, the backup check lists the seeds but offers no
  /// test.
  final Future<void> Function(BuildContext context)? onBackUp;

  /// The trailing widget of the row of the wallet [walletId], or null.
  final Widget Function(BuildContext context, String walletId)? walletTrailing;

  const ViewsHost({this.onBackUp, this.walletTrailing});
}
