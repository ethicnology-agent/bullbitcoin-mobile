import 'package:material_ui/material_ui.dart';

/// The digits typed on one PIN pad, and whether they are shown.
///
/// Owned by the screen that shows them, never published in a bloc state: the
/// PIN reaches a bloc once, as the argument of the command that uses it, and
/// [take] forgets it as it hands it over.
final class PinEntry extends ChangeNotifier {
  final int maxLength;
  String _digits = '';
  bool _obscure = true;

  PinEntry({required this.maxLength});

  int get length => _digits.length;

  bool get obscure => _obscure;

  /// For the PIN dots alone, which draw a digit only while [obscure] is off.
  String get digits => _digits;

  void add(int digit) {
    if (_digits.length >= maxLength) return;
    _digits = '$_digits$digit';
    notifyListeners();
  }

  void remove() {
    if (_digits.isEmpty) return;
    _digits = _digits.substring(0, _digits.length - 1);
    notifyListeners();
  }

  void toggleObscure() {
    _obscure = !_obscure;
    notifyListeners();
  }

  /// The PIN, forgotten here as it is returned.
  String take() {
    final pin = _digits;
    clear();
    return pin;
  }

  void clear() {
    if (_digits.isEmpty) return;
    _digits = '';
    notifyListeners();
  }

  @override
  String toString() => 'PinEntry(length: $length)';
}
