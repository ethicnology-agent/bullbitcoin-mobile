import 'package:primitives/primitives.dart';

/// What a notification is about, so a policy can tell which wallet view it
/// belongs to. It carries identities only, never user-facing text.
sealed class NotificationOwner {
  const NotificationOwner();
}

/// A wallet's payments: owned by the views holding the wallet [walletId].
final class WalletNotificationOwner extends NotificationOwner {
  final String walletId;

  WalletNotificationOwner(this.walletId) {
    if (walletId.isEmpty) throw ArgumentError('Wallet ID must not be empty');
  }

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
  bool operator ==(Object other) =>
      other is SeedNotificationOwner && other.parent == parent;

  @override
  int get hashCode => Object.hash(SeedNotificationOwner, parent);
}
