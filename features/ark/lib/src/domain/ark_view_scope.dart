import 'package:ark/ark.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

import 'ark_failure.dart';

/// The wallet view in use, as Ark sees it: an Ark account follows the seed
/// it derives from ([ArkAccountId.parent]), so it is visible only in the
/// views holding that seed. Read at each question: a lock or a view switch
/// changes the answer, never a copy kept by the caller.
abstract interface class ArkViewScope {
  /// The session in use, as an opaque token compared by equality: every
  /// lock, unlock and view switch gives a different one. Err when unreadable.
  @useResult
  Future<Result<Object, ArkFailure>> session();

  /// Ok(true) when the active view holds the seed [parent], Ok(false) when it
  /// does not, Err when the scope cannot be read.
  @useResult
  Future<Result<bool, ArkFailure>> holdsSeed(Fingerprint parent);
}

/// The admission of one account by the session that was in use: a command
/// keeps it and asks [isCurrent] before publishing a result or acting.
final class ArkViewAdmission {
  final ArkViewScope _scope;
  final Fingerprint _parent;
  final Object _session;

  const ArkViewAdmission._(this._scope, this._parent, this._session);

  /// Whether the admitting session is still in use and still holds the seed.
  /// Any unreadable answer is a no.
  Future<bool> isCurrent() async {
    final session = await _scope.session();
    if (session case Ok(:final value) when value == _session) {
      return switch (await _scope.holdsSeed(_parent)) {
        Ok(value: true) => true,
        _ => false,
      };
    }
    return false;
  }
}

/// Admits a command on [account] in the active view. An account the view
/// does not hold is unavailable, exactly as an absent one; an unreadable
/// scope is a visible failure, never an empty success.
@useResult
Future<Result<ArkViewAdmission, ArkFailure>> admitArkAccount(
  ArkViewScope scope,
  ArkAccountId account,
) async {
  final Object session;
  switch (await scope.session()) {
    case Err():
      return const Err(ArkFeatureStorageFailure());
    case Ok(:final value):
      session = value;
  }
  return switch (await scope.holdsSeed(account.parent)) {
    Ok(value: true) => Ok(ArkViewAdmission._(scope, account.parent, session)),
    Ok() => const Err(ArkServiceUnavailableFailure()),
    Err() => const Err(ArkFeatureStorageFailure()),
  };
}
