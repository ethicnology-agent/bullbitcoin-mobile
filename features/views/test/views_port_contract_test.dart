import 'package:secrets/storage.dart' show ViewId, ViewSummary;

import 'support/fake_views_port.dart';
import 'support/views_port_contract.dart';

void main() {
  deletionContract('FakeViewsPort', ({required hiddenHolder}) async {
    const deletable = ViewId('cold');
    final inUse = FakeViewsPort().views.single;
    final port = FakeViewsPort()
      ..views = [
        inUse,
        const ViewSummary(
          id: deletable,
          name: 'Cold storage',
          isProtected: true,
          backgroundEnabled: false,
        ),
      ]
      // The view in use holds seed A and a watch-only wallet; Cold storage
      // holds seed B alone.
      ..walletList = [
        for (final wallet in FakeViewsPort().walletList)
          if (wallet.secret != seedB) wallet,
      ]
      ..viewSeeds = {
        inUse.id: {seedA},
        deletable: {seedB},
      }
      ..hiddenSeeds = hiddenHolder ? {seedB} : const {};
    return (
      port: port,
      deletable: deletable,
      seed: seedB,
      remaining: [inUse.id],
    );
  });
}
