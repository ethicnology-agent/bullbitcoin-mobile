import 'package:primitives/primitives.dart';

import '../entities/wallet_unit.dart';
import '../views_failure.dart';
import '../views_port.dart';

/// The seeds among [WalletUnit]s of the view in use that lack a tested
/// backup, for the badge of their group. Only seeds of these units are kept.
final class ListUntestedSeedsUsecase {
  final ViewsPort _port;

  const ListUntestedSeedsUsecase(this._port);

  Future<Result<Set<Fingerprint>, ViewsFailure>> execute(
    List<WalletUnit> units,
  ) async {
    final seeds = {
      for (final unit in units)
        if (unit is SeedUnit) unit.secret,
    };
    if (seeds.isEmpty) return const Ok({});
    final missing = await _port.unbacked(secrets: seeds, everyView: false);
    return missing.map((value) => value.toSet().intersection(seeds));
  }
}
