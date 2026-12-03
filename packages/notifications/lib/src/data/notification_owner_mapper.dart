import 'package:primitives/primitives.dart';

import '../domain/notification_owner.dart';

/// Maps a [NotificationOwner] to and from its stored form in the outbox.
abstract final class NotificationOwnerMapper {
  static String encode(NotificationOwner owner) => switch (owner) {
    WalletNotificationOwner(:final walletId) => 'wallet:$walletId',
    SeedNotificationOwner(:final parent) => 'seed:${parent.hex}',
  };

  /// The owner stored as [value], or null when it is not one.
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
