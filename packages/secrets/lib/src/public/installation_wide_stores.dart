/// Whether the stores shared by every view of the installation are off (R3).
///
/// Exchange, Payjoin, RecoverBull, swap history, details, rescue and the
/// auto-swap target, Ark, Silent Payments, BIP-329 label export and support-log
/// export keep one store for the whole installation, so they cannot tell the
/// views apart. In a build with multiple views, once any PIN exists, each
/// owning member hides its entries and refuses its operations while [off]
/// holds, so a session cannot read or write what another view put there.
///
/// The answer depends neither on how many views exist nor on which the session
/// opened: a single protected view answers like several, so the refusal
/// reveals nothing about other views. A build without multiple views always
/// answers false without reading anything; in a build with them, an
/// unreadable answer is off.
abstract interface class InstallationWideStores {
  /// Whether the installation-wide stores are off now. Read again at every
  /// decision: a PIN created during the session turns them off.
  Future<bool> off();

  /// The answer read again after each credential command, in a build with
  /// multiple views; a build without them never emits. An owner holding a
  /// live session (a socket, a scan) closes it when this emits true.
  Stream<bool> get changes;
}
