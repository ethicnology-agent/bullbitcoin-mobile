import 'package:primitives/primitives.dart';

import 'entities/swap.dart';
import 'entities/swap_failure.dart';

/// Every readable stored swap answering to an id or a transaction, before
/// any wallet view filter. The view-scoped read decides ambiguity only among
/// the candidates the open view may see, so a swap hidden from it can neither
/// shadow nor fail a lookup.
abstract interface class SwapCandidates {
  Future<Result<List<Swap>, SwapsFailure>> candidatesById(String swapId);

  Future<Result<List<Swap>, SwapsFailure>> candidatesByTxId(String txId);

  /// A signal on every stored change to a row holding [swapId], on any of
  /// the environment's networks.
  Stream<void> changes(String swapId);
}
