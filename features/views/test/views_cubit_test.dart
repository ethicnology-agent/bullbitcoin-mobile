import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:secrets/storage.dart' show ViewId, ViewSummary;
import 'package:views/src/domain/entities/view_wallet.dart';
import 'package:views/src/views_feature.dart' show viewsCubit;

import 'support/fake_views_port.dart';

void main() {
  test('a switch by command drops the previous wallets at once and ignores '
      'a read started before it', () async {
    final port = FakeViewsPort()
      ..views = [
        FakeViewsPort().views.single,
        const ViewSummary(
          id: ViewId('cold'),
          name: 'Cold storage',
          isProtected: false,
          backgroundEnabled: true,
        ),
      ];
    final cubit = viewsCubit(port);
    addTearDown(cubit.close);
    await pumpEventQueue();
    expect(cubit.state.units, hasLength(3));

    // A read of the view in use, still running when the switch happens.
    final stale = port.holdWallets = Completer<void>();
    port.emitChange();
    await pumpEventQueue();

    final cold = <ViewWallet>[port.walletList.last];
    port
      ..holdWallets = null
      ..walletList = cold;
    expect(await cubit.activate(const ViewId('cold')), isTrue);
    expect(cubit.state.active, const ViewId('cold'));
    expect(cubit.state.units, isNull);

    await pumpEventQueue();
    expect(cubit.state.units?.single.wallets, cold);

    stale.complete();
    await pumpEventQueue();
    expect(cubit.state.units?.single.wallets, cold);
  });
}
