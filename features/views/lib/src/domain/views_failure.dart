import 'package:primitives/primitives.dart';

/// Why a view operation did not happen. Nothing changed.
sealed class ViewsFailure extends Failure {
  const ViewsFailure([super.logMessage]);
}

/// The app is locked or the view is no longer one this session opened.
final class ViewsUnavailableFailure extends ViewsFailure {
  const ViewsUnavailableFailure() : super('views unavailable');
}

/// The last view cannot be deleted.
final class ViewsLastViewFailure extends ViewsFailure {
  const ViewsLastViewFailure() : super('last view');
}

/// The view in use cannot be deleted.
final class ViewsInUseFailure extends ViewsFailure {
  const ViewsInUseFailure() : super('view in use');
}

/// The name is empty, too long or on several lines.
final class ViewsInvalidNameFailure extends ViewsFailure {
  const ViewsInvalidNameFailure() : super('invalid name');
}

/// A proposed PIN cannot be set. One failure whatever the reason, so the
/// refusal never tells whether another view already uses that PIN, how many
/// PINs exist or how many attempts remain.
final class ViewsPinRefusedFailure extends ViewsFailure {
  const ViewsPinRefusedFailure() : super('pin refused');
}

/// PINs are refused until [remaining] has passed, after failed attempts.
/// Nothing was tried and nothing changed.
final class ViewsPinCooldownFailure extends ViewsFailure {
  final Duration remaining;

  const ViewsPinCooldownFailure(this.remaining) : super('pin cooldown');
}

/// A seed the PIN would protect lacks a tested backup. Nothing changed.
final class ViewsBackupRequiredFailure extends ViewsFailure {
  final List<Fingerprint> missing;

  ViewsBackupRequiredFailure(Iterable<Fingerprint> missing)
    : missing = List.unmodifiable(missing),
      super('backup required');
}

/// The operation is not wired to the inventory yet. Nothing was written.
final class ViewsUnsupportedFailure extends ViewsFailure {
  const ViewsUnsupportedFailure() : super('unsupported');
}

/// Anything else, a storage fault included. The user sees a generic
/// message, never the cause.
final class ViewsUnexpectedFailure extends ViewsFailure {
  const ViewsUnexpectedFailure() : super('unexpected');
}

/// Deletion could not safely release the view.
final class ViewsHoldsSecretsFailure extends ViewsFailure {
  const ViewsHoldsSecretsFailure() : super("view deletion refused");
}
