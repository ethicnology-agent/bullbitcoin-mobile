import 'package:secrets/storage.dart' show ViewId, ViewSummary;

import 'support/fake_views_port.dart';
import 'support/views_port_contract.dart';

void main() {
  deletionContract('FakeViewsPort', ({required hiddenHolder}) async {
    const deletable = ViewId('cold');
    final port = FakeViewsPort()
      ..views = [
        FakeViewsPort().views.single,
        const ViewSummary(
          id: deletable,
          name: 'Cold storage',
          isProtected: true,
          backgroundEnabled: false,
        ),
      ]
      ..hiddenHolders = hiddenHolder ? {seedB} : const {};
    return (port: port, deletable: deletable);
  });
}
