import 'package:flutter/widgets.dart';

/// The PIN the settings unlock step verified, held by the settings flow's
/// widget for as long as that route lives, never by a bloc. A change or removal
/// hands it to its command in the event that runs it; the flow forgets it when
/// the route closes.
final class VerifiedPinHolder {
  String? _pin;

  String? get value => _pin;

  void keep(String pin) => _pin = pin;

  void forget() => _pin = null;
}

class VerifiedPinScope extends InheritedWidget {
  final VerifiedPinHolder holder;

  const VerifiedPinScope({
    super.key,
    required this.holder,
    required super.child,
  });

  /// The PIN verified in this flow, or null outside one or before the unlock.
  static String? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<VerifiedPinScope>()?.holder.value;

  @override
  bool updateShouldNotify(VerifiedPinScope oldWidget) =>
      holder != oldWidget.holder;
}
