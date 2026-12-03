import 'package:primitives/primitives.dart';

import 'entities/swap_failure.dart';

/// The wallet view open in the foreground session, as the swap engine needs
/// it. The composition root implements it over the session owner.
abstract interface class SwapsViewScope {
  /// The view open now, captured for one operation. Fails when no view is
  /// open or the session cannot be read.
  Future<Result<SwapsView, SwapsFailure>> current();
}

/// One open view, valid until the session is locked or switched.
abstract interface class SwapsView {
  /// Opaque and stable identifier of the view.
  String get id;

  /// Whether this exact opening is still current.
  bool get isCurrent;

  /// Whether the view holds [walletId]. `false` hides the wallet's data as
  /// absent; an [Err] is a storage failure, never an answer.
  Future<Result<bool, SwapsFailure>> holdsWallet(String walletId);
}
