import 'package:primitives/primitives.dart';

/// A wallet of the view in use, as the views screens show it: no descriptor,
/// no key, only what names it.
final class ViewWallet {
  final String id;

  /// The user's label, when the wallet has one.
  final String? label;

  /// The chain and environment, or null when the stored code is unknown.
  final Network? network;

  /// The seed it derives from; null for a watch-only or hardware wallet.
  final Fingerprint? secret;

  const ViewWallet({
    required this.id,
    required this.label,
    required this.network,
    required this.secret,
  });

  bool get isWatchOnly => secret == null;

  bool get isLiquid => network is LiquidNetwork;
}
