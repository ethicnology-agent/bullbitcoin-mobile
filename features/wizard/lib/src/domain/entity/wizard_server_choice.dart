/// A server address the user typed before the app owned a database.
///
/// The wizard never reaches the network: the address is normalised here and
/// then probed by the network feature once the app is initialised. Validation
/// of the shape happens where the address is entered, against the same
/// parsers the runtime uses, so an obviously wrong address is refused before
/// it is staged.
final class WizardServerChoice {
  final String url;

  /// Whether the probe must use TLS, already resolved from the address form
  /// (`:s` / `:t` suffix, `.onion` host or the scheme).
  final bool enableSsl;

  const WizardServerChoice._(this.url, this.enableSsl);

  /// Trims [url] and keeps [enableSsl]; null when nothing usable was typed.
  static WizardServerChoice? tryCreate(String url, {required bool enableSsl}) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return null;
    return WizardServerChoice._(trimmed, enableSsl);
  }
}
