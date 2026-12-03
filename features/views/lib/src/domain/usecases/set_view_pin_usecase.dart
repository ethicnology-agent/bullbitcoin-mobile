import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId;

import '../views_failure.dart';
import '../views_port.dart';

/// "Use a different PIN" for an opened, protected view. The proposal is
/// counted like an unlock; the PIN is not kept.
final class SetViewPinUsecase {
  final ViewsPort _port;

  const SetViewPinUsecase(this._port);

  Future<Result<void, ViewsFailure>> execute(
    ViewId id, {
    required String pin,
  }) => _port.setPin(id, pin);
}
