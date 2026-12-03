/// The PIN a new view opens with. The PINs it carries are never printed.
sealed class NewViewProtection {
  const NewViewProtection();

  /// The PIN of the view in use, or none while no view has a PIN.
  const factory NewViewProtection.inherit() = InheritedPin;

  /// The first PIN, for every view, the new one included, in one step.
  const factory NewViewProtection.everyView(String pin) = EveryViewPin;

  /// The first PIN for the existing views and another for the new one, in
  /// one step.
  const factory NewViewProtection.split({
    required String everyView,
    required String own,
  }) = SplitPins;

  /// A PIN of the new view's own, once views have one.
  const factory NewViewProtection.own(String pin) = OwnPin;
}

final class InheritedPin extends NewViewProtection {
  const InheritedPin();

  @override
  String toString() => 'InheritedPin()';
}

final class EveryViewPin extends NewViewProtection {
  final String pin;

  const EveryViewPin(this.pin);

  @override
  String toString() => 'EveryViewPin(<redacted>)';
}

final class SplitPins extends NewViewProtection {
  final String everyView;
  final String own;

  const SplitPins({required this.everyView, required this.own});

  @override
  String toString() => 'SplitPins(<redacted>, <redacted>)';
}

final class OwnPin extends NewViewProtection {
  final String pin;

  const OwnPin(this.pin);

  @override
  String toString() => 'OwnPin(<redacted>)';
}
