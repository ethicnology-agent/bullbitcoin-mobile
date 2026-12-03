import 'package:swaps/src/log.dart';

/// User-triggered refresh of ongoing swaps visible in the open wallet view.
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
