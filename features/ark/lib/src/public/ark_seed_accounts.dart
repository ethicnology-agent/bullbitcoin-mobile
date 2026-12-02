import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

import '../domain/ark_failure.dart';

/// The parent seed of every enabled Ark account on the active network, read
/// from the custody registry and the routing preferences only.
///
/// Reading never opens the Ark runtime, its native client or its maintenance,
/// and needs no network. Its only effect: when startup has not opened the
/// custody registry yet, it opens that existing SQLite file (never creating
/// one) and keeps the handle, as startup would. One entry per account:
/// several accounts of one seed repeat its fingerprint. A network without the Ark
/// capability answers [ArkNetworkUnavailableFailure].
final class ArkSeedAccounts {
  final Future<Result<List<Fingerprint>, ArkFailure>> Function() _list;

  const ArkSeedAccounts(this._list);

  @useResult
  Future<Result<List<Fingerprint>, ArkFailure>> listEnabledParents() => _list();
}
