import 'dart:io';

import 'package:bb_mobile/wallet_inventory_setup.dart';
import 'package:bull_payjoin/bull_payjoin.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';

import 'support/inventory_fixture.dart';

class _Sessions extends Mock implements PayjoinSessions {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'active Payjoin refuses wallet, seed and view removal before mutation',
    () async {
      FakeSecureStoragePlatform().install();
      final directory = await Directory.systemTemp.createTemp('payjoin-veto-');
      addTearDown(() => directory.delete(recursive: true));
      final sessions = _Sessions();
      registerFallbackValue(PayjoinSessionFilter());
      final queries = <String?>[];
      late PayjoinSession active;
      when(() => sessions.list(any())).thenAnswer((invocation) async {
        final filter =
            invocation.positionalArguments.single as PayjoinSessionFilter;
        expect(filter.ongoingOnly, isTrue);
        queries.add(filter.walletId);
        return Ok([if (filter.walletId == active.walletId) active]);
      });
      final authority = SessionAuthority();
      final fixture = await InventoryFixture.open(
        directory,
        authority: authority,
        viewWalletDependencies: (_, departing) =>
            payjoinDeletionHold(sessions, departing),
      );
      addTearDown(fixture.close);
      final inventory = fixture.inventory;
      final secrets = Secrets(
        authority: authority,
        scratchDirectory: () async => directory.path,
      );
      final authentication = _ok(await inventory.authenticate(''));
      final opened = authentication.views ?? fail('expected an opened view');
      final session =
          inventory.foregroundSession.capture() ??
          fail('expected a live session');
      final seed = _ok(await secrets.generate());
      await fixture.registerMnemonic(seed);
      const other = 'other-wallet';
      await fixture.addPublicWallet(id: other, network: 'bitcoinMainnet');
      final wallets = _ok(await inventory.listWallets());
      final wallet = wallets.singleWhere((wallet) => wallet.id != other);
      final admin = opened.administration(session);
      final otherView = _ok(
        await admin.create(name: 'Other', secrets: {seed.id}),
      );
      final now = DateTime.utc(2026);
      active = PayjoinReceiverSession(
        status: PayjoinStatus.requested,
        id: 'active-session',
        network: BitcoinNetwork.mainnet,
        walletId: wallet.id,
        createdAt: now,
        expiresAt: now.add(const Duration(minutes: 5)),
        payjoinUri: 'test-uri',
      );

      expect(await inventory.deleteWallet(other, session: session), isA<Ok>());
      for (final remove in [
        () => inventory.deleteWallet(wallet.id, session: session),
        () => admin.detach(seed.id),
        () => admin.delete(otherView.id),
      ]) {
        final result = await remove();
        expect(result, isA<Err<void, SecretFailure>>());
        expect((result as Err).failure, isA<SecretInUseFailure>());
        expect(_ok(await inventory.findWallet(wallet.id)), isNotNull);
        expect(
          _ok(await inventory.referencedFingerprints()),
          contains(seed.id),
        );
        expect(opened.views.map((view) => view.id), contains(otherView.id));
      }
      expect(queries, [other, wallet.id, wallet.id, wallet.id]);
      _ok(await opened.activate(otherView.id));
      expect(_ok(await inventory.findWallet(wallet.id)), isNotNull);
      expect(_ok(await inventory.referencedFingerprints()), contains(seed.id));
    },
  );
}

T _ok<T, F extends Failure>(Result<T, F> result) =>
    result.fold((value) => value, (failure) => fail('${failure.runtimeType}'));
