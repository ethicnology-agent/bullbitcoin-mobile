import 'package:primitives/primitives.dart';

/// What a notification is about, so a policy can tell which wallet view it
/// belongs to. It carries identities only, never user-facing text.
sealed class NotificationOwner {
  const NotificationOwner();

  /// The persisted form; [NotificationOwner.decode] reads it back.
  String get encoded;

  /// The owner persisted as [value], or null when it is not one.
  static NotificationOwner? decode(String value) {
    final separator = value.indexOf(':');
    if (separator <= 0 || separator == value.length - 1) return null;
    final identity = value.substring(separator + 1);
    switch (value.substring(0, separator)) {
      case 'wallet':
        return WalletNotificationOwner(identity);
      case 'seed':
        final parent = Fingerprint.tryParse(identity);
        return parent == null || parent.hex != identity
            ? null
            : SeedNotificationOwner(parent);
      default:
        return null;
    }
  }
}

/// A wallet's payments: owned by the views holding the wallet [walletId].
final class WalletNotificationOwner extends NotificationOwner {
  final String walletId;

  WalletNotificationOwner(this.walletId) {
    if (walletId.isEmpty) throw ArgumentError('Wallet ID must not be empty');
  }

  @override
  String get encoded => 'wallet:$walletId';

  @override
  bool operator ==(Object other) =>
      other is WalletNotificationOwner && other.walletId == walletId;

  @override
  int get hashCode => Object.hash(WalletNotificationOwner, walletId);
}

/// Events of an account derived from a seed, such as Ark: owned by the views
/// holding the seed [parent].
final class SeedNotificationOwner extends NotificationOwner {
  final Fingerprint parent;

  const SeedNotificationOwner(this.parent);

  @override
  String get encoded => 'seed:${parent.hex}';

  @override
  bool operator ==(Object other) =>
      other is SeedNotificationOwner && other.parent == parent;

  @override
  int get hashCode => Object.hash(SeedNotificationOwner, parent);
}
