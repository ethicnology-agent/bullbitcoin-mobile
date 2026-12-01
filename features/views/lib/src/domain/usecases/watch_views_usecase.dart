import '../views_port.dart';

/// Signals every change of the views, of the view in use or of the lock.
final class WatchViewsUsecase {
  final ViewsPort _port;

  const WatchViewsUsecase(this._port);

  Stream<void> execute() => _port.changes;
}
