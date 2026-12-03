import 'package:labels/src/domain/label_failure.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

/// The wallets the active view holds, as far as the labels export needs them.
///
/// `Ok(false)` means the wallet is not in this view and is treated as absent; a
/// storage failure is an `Err`, never an empty or negative answer.
abstract interface class LabelsViewScope {
  @useResult
  Future<Result<bool, LabelFailure>> holdsWallet(String walletId);
}
