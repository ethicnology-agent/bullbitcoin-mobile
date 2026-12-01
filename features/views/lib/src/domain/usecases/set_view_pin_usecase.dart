import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId;

import '../views_failure.dart';
import '../views_port.dart';

/// "Use a different PIN" for an opened, protected view. The PIN of the view
/// in use is proven first, counted like an unlock. Neither PIN is kept.
final class SetViewPinUsecase {
  final ViewsPort _port;

  const SetViewPinUsecase(this._port);

  Future<Result<void, ViewsFailure>> execute(
    ViewId id, {
    required String pin,
    required String currentPin,
  }) => _port.setPin(id, pin: pin, currentPin: currentPin);
}
