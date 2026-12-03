import 'package:bull_payjoin/src/domain/payjoin_failure.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

/// The wallets the open view may see. A Payjoin session is visible only
/// through the wallet it belongs to.
abstract interface class PayjoinViewScope {
  /// Pins the scope to the session that started an operation.
  PayjoinViewScope capture();

  /// Whether this captured view can still publish an answer.
  bool get isCurrent;

  /// `Ok(true)` when the open view holds [walletId] and `Ok(false)` when it
  /// does not, in which case the wallet's sessions are treated as absent. An
  /// unreadable membership is an `Err`: a visible failure, never an empty or
  /// absent answer.
  @useResult
  Future<Result<bool, PayjoinFailure>> holdsWallet(String walletId);
}
