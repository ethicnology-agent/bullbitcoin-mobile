import 'dart:io';

import 'package:bb_mobile/view_scope_adapters.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bull_recoverbull/testing.dart' show SecretsRecoverBullViewScope;
import 'package:labels/setup.dart' show SessionLabelViews;
import 'package:silent/setup.dart' show SecretsSilentViewScope;
import 'package:swap_feature/testing.dart' show SecretsSwapsViewScope;
import 'package:transactions/testing.dart'
    show SecretsPayjoinView, SecretsTransactionsViewScope;
import 'package:notifications/notifications.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart' show FetchSecretFailure;
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';

import 'support/inventory_fixture.dart';

T _value<T, F extends Failure>(Result<T, F> result) =>
    (result as Ok<T, F>).value;

const _wallet = 'wpkh([01234567/84h/1h/0h])';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'background denies another view and a locked Mirage installation',
    () async {
      FakeSecureStoragePlatform().install();
      final directory = await Directory.systemTemp.createTemp(
        'view-notifications-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final fixture = await InventoryFixture.open(directory);
      addTearDown(fixture.close);
      final inventory = fixture.inventory;
      await fixture.addPublicWallet(id: _wallet, network: 'bitcoinTestnet');
      final original = inventory.viewScope.capture();
      expect(original, isNotNull);
      final opened = inventory.openedViews;
      if (original == null || opened == null) fail('Expected an open view');
      final emptyView = _value(
        await opened.administration(original.token).create(name: 'Empty'),
      );
      expect(await inventory.setCredential('582039'), isA<Ok>());
      final database = _value(
        await BackgroundWalletDescriptors.open(
          file: File('${directory.path}/test-secrets.sqlite'),
          admission: fixture.admission,
        ),
      );
      addTearDown(database.close);
      final policy = BackgroundViewNotificationPolicy(database.mirageActive);
      final bridge = ForegroundNotificationPolicyBridge(
        ViewNotificationPolicy(inventory.viewScope),
      );
      var bridgeOpen = true;
      addTearDown(() {
        if (bridgeOpen) bridge.close();
      });
      final owner = WalletNotificationOwner(_wallet);
      expect(_value(await policy.mayNotify(owner)), isTrue);
      expect(await opened.activate(emptyView.id), isA<Ok>());
      expect(_value(await policy.mayNotify(owner)), isFalse);
      expect(original.isCurrent, isFalse);
      expect(await original.holdsWallet(_wallet), isA<Err>());
      await inventory.lock();
      expect(_value(await policy.mayNotify(owner)), isFalse);
      bridge.close();
      bridgeOpen = false;
      expect(_value(await database.mirageActive()), isTrue);
      expect(_value(await policy.mayNotify(owner)), isFalse);
    },
  );

  test(
    'feature adapters use the captured ownership of their own view',
    () async {
      FakeSecureStoragePlatform().install();
      final directory = await Directory.systemTemp.createTemp(
        'view-feature-adapters-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final fixture = await InventoryFixture.open(directory);
      addTearDown(fixture.close);
      final inventory = fixture.inventory;
      final scope = inventory.viewScope;
      final first = scope.capture();
      final opened = inventory.openedViews;
      if (first == null || opened == null) fail('Expected an open view');
      await fixture.addPublicWallet(id: _wallet, network: 'bitcoinTestnet');
      final other = _value(
        await opened.administration(first.token).create(name: 'Other'),
      );
      final owner = Fingerprint('aabbccdd');
      const otherWallet = 'wpkh([aabbccdd/84h/1h/0h])';
      Future<void> addSeed(String view, String fingerprint, String id) =>
          inventory.insertWalletInViewForTesting(
            view: view,
            wallet: RegisteredWallet(
              id: id,
              network: 'bitcoinTestnet',
              masterFingerprint: fingerprint,
              secretFingerprint: fingerprint,
              signer: 'local',
              xpub: 'public-key-marker',
              externalDescriptor: 'wpkh(public-key-marker/0/*)',
              internalDescriptor: 'wpkh(public-key-marker/1/*)',
              label: '',
              birthday: null,
              isDefault: false,
            ),
          );
      await addSeed(other.id.value, owner.hex, otherWallet);
      final swaps = SecretsSwapsViewScope(scope);
      final transactions = SecretsTransactionsViewScope(scope.capture);
      final payjoin = SecretsPayjoinView(scope.capture);
      final labels = SessionLabelViews(scope);
      final silent = SecretsSilentViewScope(scope);
      final recoverBull = SecretsRecoverBullViewScope(scope);
      final ark = SecretsArkViewScope(scope);

      expect(_value(await silent.isLegacyView()), isTrue);
      expect(_value(await silent.isSoleView()), isFalse);
      final firstTx = _value(await transactions.current());
      final firstPayjoin = payjoin.capture();
      final firstSwap = _value(await swaps.current());
      final firstLabels = labels.capture();
      if (firstLabels == null) fail('Expected labels in the open view');
      final firstRecovery = _value(await recoverBull.current());
      expect(_value(await firstTx.walletIds()), [_wallet]);
      for (final holds in [
        firstTx.holdsWallet,
        firstPayjoin.holdsWallet,
        firstSwap.holdsWallet,
        firstLabels.holdsWallet,
      ]) {
        expect(_value(await holds(_wallet)), isTrue);
        expect(_value(await holds(otherWallet)), isFalse);
      }
      expect(_value(await silent.holdsSeed(owner)), isFalse);
      expect(_value(await ark.holdsSeed(owner)), isFalse);
      expect(_value(await firstRecovery.holdsSeed(owner)), isFalse);

      expect(await opened.activate(other.id), isA<Ok>());
      expect(_value(await silent.isLegacyView()), isFalse);
      expect(_value(await silent.holdsSeed(owner)), isTrue);
      expect(_value(await ark.holdsSeed(owner)), isTrue);
      final otherRecovery = _value(await recoverBull.current());
      expect(_value(await otherRecovery.holdsSeed(owner)), isTrue);
      final otherTx = _value(await transactions.current());
      expect(_value(await otherTx.walletIds()), [otherWallet]);
      for (final holds in [
        firstTx.holdsWallet,
        firstPayjoin.holdsWallet,
        firstSwap.holdsWallet,
        firstLabels.holdsWallet,
      ]) {
        expect(await holds(_wallet), isA<Err>());
      }

      await addSeed(other.id.value, 'malformed', 'broken-wallet');
      expect(await ark.holdsSeed(owner), isA<Err>());
      expect(await silent.holdsSeed(owner), isA<Err>());
      expect(await otherRecovery.holdsSeed(owner), isA<Err>());
    },
  );

  test('unreadable background state refuses notification permission', () async {
    final policy = BackgroundViewNotificationPolicy(
      () async => const Err(FetchSecretFailure()),
    );
    expect(
      await policy.mayNotify(WalletNotificationOwner(_wallet)),
      isA<Err<bool, NotificationsFailure>>().having(
        (error) => error.failure,
        'failure',
        isA<NotificationsPolicyUnavailableFailure>(),
      ),
    );
  });
}
