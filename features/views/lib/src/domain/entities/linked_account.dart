import 'package:primitives/primitives.dart';

/// What a linked account is. The views feature names each kind itself.
enum LinkedAccountKind { silentPayments, ark }

/// An account derived from a seed but kept outside the wallet inventory, such
/// as the Silent Payments account or an Ark account (a BIP85 child). It goes
/// with its seed: selecting the seed for a new view takes it too. Its stores
/// are installation-wide, so it is shared by every view and turned off once
/// views have a PIN.
final class LinkedAccount {
  final Fingerprint parent;
  final LinkedAccountKind kind;

  const LinkedAccount({required this.parent, required this.kind});
}

/// A feature's published read of the seeds its accounts derive from: one entry
/// per account, empty or a failure when the feature is unavailable here.
typedef SeedsReader = Future<Result<List<Fingerprint>, Failure>> Function();

/// Selects that reader at each read, or null when the feature is not mounted.
typedef SeedsSource = SeedsReader? Function();
