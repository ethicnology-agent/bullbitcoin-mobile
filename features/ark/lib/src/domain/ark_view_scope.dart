import 'package:ark/ark.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

import 'ark_failure.dart';

/// The wallet view in use, as Ark sees it: an Ark account follows the seed
/// it derives from ([ArkAccountId.parent]), so it is visible only in the
/// views holding that seed. Read at each question: a lock or a view switch
/// changes the answer, never a copy kept by the caller.
abstract interface class ArkViewScope {
  /// Ok(true) when the active view holds the seed [parent], Ok(false) when it
  /// does not, Err when the scope cannot be read.
  @useResult
  Future<Result<bool, ArkFailure>> holdsSeed(Fingerprint parent);
}

/// Admits a command on [account] in the active view. An account the view
/// does not hold is unavailable, exactly as an absent one; an unreadable
/// scope is a visible failure, never an empty success.
@useResult
Future<Result<void, ArkFailure>> admitArkAccount(
  ArkViewScope scope,
  ArkAccountId account,
) async => switch (await scope.holdsSeed(account.parent)) {
  Ok(value: true) => const Ok(null),
  Ok() => const Err(ArkServiceUnavailableFailure()),
  Err() => const Err(ArkFeatureStorageFailure()),
};
