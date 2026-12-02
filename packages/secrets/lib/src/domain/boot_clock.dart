/// Time since the device booted, sleep included, read on a clock the user
/// cannot set. It restarts from zero at every boot; wall-clock changes never
/// move it.
abstract interface class BootClock {
  /// The current reading, or null when the platform cannot give one. A null
  /// reading lets no failed attempt be forgotten.
  Duration? now();

  /// What identifies the current boot, the same for every reading until the
  /// device restarts, or null when the platform cannot tell. A reading is
  /// compared with one from another boot only through this.
  String? bootId();
}
