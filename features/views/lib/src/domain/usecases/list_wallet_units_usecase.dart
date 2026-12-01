import 'package:primitives/primitives.dart';

import '../entities/wallet_unit.dart';
import '../views_failure.dart';
import '../views_port.dart';

/// The wallets of the view in use, grouped into the units a new view takes.
final class ListWalletUnitsUsecase {
  final ViewsPort _port;

  const ListWalletUnitsUsecase(this._port);

  Future<Result<List<WalletUnit>, ViewsFailure>> execute() async =>
      (await _port.wallets()).map(WalletUnit.group);
}
