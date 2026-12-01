import 'package:meta/meta.dart';

/// How a new view is protected. Protection is all or none: once one view has a
/// PIN every view has one.
///
/// A PIN carried here is a candidate, compared and then derived; it is never
/// stored or logged.
sealed class ViewProtection {
  const ViewProtection();

  /// The PIN of the view in use, or none while no view has one.
  const factory ViewProtection.inherit() = InheritedProtection;

  /// The first PIN, for every view including the new one. Only while no view
  /// has a PIN.
  const factory ViewProtection.everyView(String pin) = EveryViewProtection;

  /// The first PIN for the existing views, and [own] for the new one. Only
  /// while no view has a PIN.
  const factory ViewProtection.split({
    required String everyView,
    required String own,
  }) = SplitProtection;

  /// A PIN of the new view's own. Only once views have a PIN.
  const factory ViewProtection.own(String pin) = OwnProtection;
}

final class InheritedProtection extends ViewProtection {
  @internal
  const InheritedProtection();
}

final class EveryViewProtection extends ViewProtection {
  final String pin;

  @internal
  const EveryViewProtection(this.pin);
}

final class SplitProtection extends ViewProtection {
  final String everyView;
  final String own;

  @internal
  const SplitProtection({required this.everyView, required this.own});
}

final class OwnProtection extends ViewProtection {
  final String pin;

  @internal
  const OwnProtection(this.pin);
}
