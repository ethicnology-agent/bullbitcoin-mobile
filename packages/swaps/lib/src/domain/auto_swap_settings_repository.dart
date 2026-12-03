import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart' show LiquidNetwork, Result;

import 'entities/auto_swap.dart';
import 'entities/swap_failure.dart';

/// Settings for one Liquid network's automatic swap, owned by one wallet
/// view: a view never reads or writes another view's settings. A storage
/// failure is a [SwapsStorageFailure], never a thrown error.
abstract interface class AutoSwapSettingsRepository {
  @useResult
  Future<Result<AutoSwap, SwapsFailure>> getAutoSwapParams(
    LiquidNetwork network, {
    required String view,
  });

  @useResult
  Future<Result<void, SwapsFailure>> updateAutoSwapParams(
    LiquidNetwork network,
    AutoSwap params, {
    required String view,
  });
}
