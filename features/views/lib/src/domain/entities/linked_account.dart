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

/// The linked accounts the host can list now. The host returns only those of
/// features available here (network capability, set up, stores on), and an
/// empty list when it cannot tell.
typedef LinkedAccountsReader = Future<List<LinkedAccount>> Function();
