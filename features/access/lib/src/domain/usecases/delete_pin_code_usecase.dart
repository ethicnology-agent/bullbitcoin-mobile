import 'package:access/src/domain/access_failure.dart';
import 'package:access/src/domain/access_inventory.dart';
import 'package:primitives/primitives.dart';

class DeletePinCodeUsecase {
  final AccessInventory _inventory;

  DeletePinCodeUsecase({required this._inventory});

  /// [currentPin] is verified again, counted like an unlock.
  Future<Result<void, AccessFailure>> execute({String? currentPin}) =>
      _inventory.removeCredential(currentPin: currentPin);
}
