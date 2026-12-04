/// How many digits an access PIN has, for the inventory and every screen that
/// takes one.
abstract final class PinLength {
  /// The fewest digits of a PIN set or changed from now on.
  static const newMinimum = 6;

  /// The fewest digits of a PIN already stored: earlier releases took four.
  static const unlockMinimum = 4;

  /// The most digits of any PIN, new or stored.
  static const maximum = 8;
}
