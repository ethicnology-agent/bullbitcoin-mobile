import 'package:swaps/src/log.dart';

/// User-triggered "look now" over every ongoing swap: clears the backoff a
/// failed action left behind and sweeps at once, so a manual refresh never
/// waits out a retry delay.
class RetryOngoingSwapsUsecase {
  final Future<void> Function() _refresh;

  const RetryOngoingSwapsUsecase(this._refresh);

  Future<void> execute() async {
    try {
      await _refresh();
    } catch (e) {
      swapsLog.warning('SWAPS: manual retry failed (${e.runtimeType})');
    }
  }
}
