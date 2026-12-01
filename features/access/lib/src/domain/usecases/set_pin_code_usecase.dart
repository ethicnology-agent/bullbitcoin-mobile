import 'package:access/src/domain/access_failure.dart';
import 'package:access/src/domain/access_inventory.dart';
import 'package:primitives/primitives.dart';

class SetPinCodeUsecase {
  final AccessInventory _inventory;

  SetPinCodeUsecase({required this._inventory});

  /// [currentPin] is required once a PIN is set: the inventory verifies it
  /// again, counted like an unlock, before changing the PIN.
  Future<Result<void, AccessFailure>> execute(
    String pinCode, {
    String? currentPin,
  }) => _inventory.setCredential(pinCode, currentPin: currentPin);
}
