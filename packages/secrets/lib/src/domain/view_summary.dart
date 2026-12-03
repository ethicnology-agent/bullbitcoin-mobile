/// A view's identifier. Knowing one is not a right to it: only the views an
/// authentication opened can be activated.
final class ViewId {
  final String value;

  const ViewId(this.value);

  @override
  bool operator ==(Object other) => other is ViewId && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => 'ViewId($value)';
}

/// What a session may know about a view it has opened. A view that was not
/// opened is never summarised, so neither its name nor its existence reaches a
/// caller that could not open it.
final class ViewSummary {
  final ViewId id;
  final String name;

  /// Whether the view requires a credential.
  final bool isProtected;

  /// Whether background sync may read the view's descriptors while locked.
  final bool backgroundEnabled;

  const ViewSummary({
    required this.id,
    required this.name,
    required this.isProtected,
    required this.backgroundEnabled,
  });
}

/// The PIN a new view takes.
sealed class ViewProtection {
  const ViewProtection();

  /// The PIN of the view in use: the new view opens with it, or has no PIN
  /// when the installation has none.
  const factory ViewProtection.inherit() = InheritedViewPin;

  /// A PIN of its own. Once a PIN exists it is a proposal, charged like a PIN
  /// change; a PIN another view already has is shared with it.
  const factory ViewProtection.pin(String pin) = ProposedViewPin;

  /// First protection of the installation, optionally with a different PIN
  /// for the new view. The existing views all take [pin].
  const factory ViewProtection.first(String pin, {String? own}) = FirstViewPin;
}

final class InheritedViewPin extends ViewProtection {
  const InheritedViewPin();
}

final class ProposedViewPin extends ViewProtection {
  final String pin;

  const ProposedViewPin(this.pin);

  @override
  String toString() => 'ProposedViewPin(<redacted>)';
}

final class FirstViewPin extends ViewProtection {
  final String pin;
  final String? own;

  const FirstViewPin(this.pin, {this.own});

  @override
  String toString() => 'FirstViewPin(<redacted>)';
}
