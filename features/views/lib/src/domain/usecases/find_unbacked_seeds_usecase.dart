import 'package:primitives/primitives.dart';

import '../views_failure.dart';
import '../views_port.dart';

/// The seeds without a tested backup that a new view would put behind a PIN.
/// Read only: the creation decides again when it writes.
final class FindUnbackedSeedsUsecase {
  final ViewsPort _port;

  const FindUnbackedSeedsUsecase(this._port);

  Future<Result<List<Fingerprint>, ViewsFailure>> execute(
    Set<Fingerprint> secrets, {
    required bool withPin,
  }) => _port.unbackedFor(secrets, withPin: withPin);
}
