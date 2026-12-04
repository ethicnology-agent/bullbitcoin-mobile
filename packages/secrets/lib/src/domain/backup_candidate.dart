/// A Bitcoin wallet visible in the calling view, with the two verdicts a
/// metadata backup needs.
final class BackupCandidate {
  final String walletId;

  /// The installation-wide safety decision: false when another view lists the
  /// wallet or holds its seed, or one of its recipient keys is carried by
  /// another wallet of any view. Never backed up, never offered a restore.
  final bool exclusive;

  /// What the calling view may be told: true when one of its recipient keys
  /// is carried by another wallet this view lists, or its keys cannot be
  /// read. A wallet not exclusive only because of another view is not
  /// ambiguous here: that reason is never shown.
  final bool ambiguousHere;

  const BackupCandidate({
    required this.walletId,
    required this.exclusive,
    required this.ambiguousHere,
  });
}
