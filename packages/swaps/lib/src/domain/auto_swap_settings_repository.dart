import 'package:primitives/primitives.dart' show LiquidNetwork;

import 'entities/auto_swap.dart';

/// Settings for one Liquid network's automatic swap, owned by one wallet
/// view: a view never reads or writes another view's settings.
abstract interface class AutoSwapSettingsRepository {
  Future<AutoSwap> getAutoSwapParams(
    LiquidNetwork network, {
    required String view,
  });

  Future<void> updateAutoSwapParams(
    LiquidNetwork network,
    AutoSwap params, {
    required String view,
  });
}
