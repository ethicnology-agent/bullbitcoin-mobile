import 'dart:async';

import 'swap_watcher.dart';
import 'usecases/log_swap_census_usecase.dart';

/// Logs a census of the view's swaps and ensures the installation's settlement
/// driver is running.
class SwapStartup {
  final LogSwapCensusUsecase _logSwapCensusUsecase;
  final SwapWatcher _swapWatcher;

  const SwapStartup(this._logSwapCensusUsecase, this._swapWatcher);

  Future<void> execute() async {
    await _logSwapCensusUsecase.execute();
    if (!_swapWatcher.isRunning) unawaited(_swapWatcher.start());
  }
}
