import 'dart:io';

import 'package:preferences/preferences.dart' hide Language;
import 'package:bull_recoverbull/setup.dart';
import 'package:bull_recoverbull/bull_recoverbull.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provisioning/provisioning.dart' show DefaultWalletProvisioning;
import 'package:secrets/secrets.dart' show Language, Secrets, WalletInventory;
import 'package:secrets/testing.dart';
import 'package:bull_recoverbull/testing.dart'
    show wholeInstallationViewForTesting;

import 'support/inventory.dart';

class _Settings extends Mock implements DeveloperEnvironmentReader {}

class _Wallets extends Mock implements WalletInventory {}

class _Provisioning extends Mock implements DefaultWalletProvisioning {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'a regtest recovery request never opens the keystore on mainnet',
    () async {
      final scratch = await Directory.systemTemp.createTemp(
        'recoverbull-network-',
      );
      addTearDown(() => scratch.delete(recursive: true));
      final storage = FakeSecureStoragePlatform()..install();
      final settings = _Settings();
      when(settings.readDeveloperEnvironment).thenAnswer(
        (_) async => Ok((
          environment: Environment.mainnet,
          isSuperuser: null,
          isDevModeEnabled: null,
        )),
      );
      final wallets = _Wallets();
      final provisioning = _Provisioning();
      final adapter = RecoverBullWalletAdapter(
        wallets,
        settings,
        Secrets(
          authority: unlockedSessionAuthority(),
          scratchDirectory: () async => scratch.path,
        ),
        provisioning,
      );
      final result = await adapter.restoreDefaults(
        VaultContext(
          fingerprint: Fingerprint('73c5da0a'),
          network: BitcoinNetwork.regtest,
        ),
        wholeInstallationViewForTesting(),
      );
      expect(result, isA<Err<VaultContext, RecoverBullFailure>>());
      expect(
        storage.reads,
        0,
        reason: 'Reject unsupported networks before custody access',
      );
      verifyZeroInteractions(wallets);
      verifyZeroInteractions(provisioning);
    },
  );
  test('an incomplete inventory never certifies a default account', () async {
    final storage = FakeSecureStoragePlatform()..install();
    final settings = _Settings();
    when(settings.readDeveloperEnvironment).thenAnswer(
      (_) async => Ok((
        environment: Environment.mainnet,
        isSuperuser: null,
        isDevModeEnabled: null,
      )),
    );
    final wallets = _Wallets();
    when(() => wallets.walletsForNetwork(BitcoinNetwork.mainnet)).thenAnswer(
      (_) async => Ok(walletSelectionForTesting([], isComplete: false)),
    );
    final adapter = RecoverBullWalletAdapter(
      wallets,
      settings,
      Secrets(
        authority: unlockedSessionAuthority(),
        scratchDirectory: () async => throw StateError('Unexpected access'),
      ),
      _Provisioning(),
    );

    expect(
      await adapter.currentDefault(),
      isA<Err<VaultContext?, RecoverBullFailure>>().having(
        (result) => result.failure,
        'failure',
        isA<VaultStorageFailure>(),
      ),
    );
    expect(storage.reads, 0);
  });

  for (final production in [Environment.mainnet, Environment.testnet]) {
    for (final startsOnRegtest in [false, true]) {
      final initial = startsOnRegtest ? Environment.regtest : production;
      final target = startsOnRegtest ? production : Environment.regtest;
      test(
        '$initial to $target refuses restore before custody or wallet writes',
        () async {
          final scratch = await Directory.systemTemp.createTemp(
            'recoverbull-switch-',
          );
          addTearDown(() => scratch.delete(recursive: true));
          final storage = FakeSecureStoragePlatform()..install();
          final settings = _Settings();
          var selected = initial;
          when(settings.readDeveloperEnvironment).thenAnswer(
            (_) async => Ok((
              environment: selected,
              isSuperuser: true,
              isDevModeEnabled: true,
            )),
          );
          final wallets = _Wallets();
          final provisioning = _Provisioning();
          final adapter = RecoverBullWalletAdapter(
            wallets,
            settings,
            Secrets(
              authority: unlockedSessionAuthority(),
              scratchDirectory: () async => scratch.path,
            ),
            provisioning,
          );
          final captured = VaultContext(
            fingerprint: Fingerprint('73c5da0a'),
            network: BitcoinNetwork.fromName(initial.name),
          );
          selected = target;
          expect(
            await adapter.restoreDefaults(
              captured,
              wholeInstallationViewForTesting(),
            ),
            isA<Err<VaultContext, RecoverBullFailure>>().having(
              (result) => result.failure,
              'failure',
              isA<VaultContextChangedFailure>(),
            ),
          );
          expect(storage.reads, 0);
          verifyZeroInteractions(wallets);
          verifyZeroInteractions(provisioning);
        },
      );
    }
  }
  for (final enabled in [false, true]) {
    test('regtest restore requires developer access: $enabled', () async {
      final scratch = await Directory.systemTemp.createTemp(
        'recoverbull-regtest-',
      );
      addTearDown(() => scratch.delete(recursive: true));
      final storage = FakeSecureStoragePlatform()..install();
      final settings = _Settings();
      when(settings.readDeveloperEnvironment).thenAnswer(
        (_) async => Ok((
          environment: Environment.regtest,
          isSuperuser: true,
          isDevModeEnabled: enabled,
        )),
      );
      final provisioning = _Provisioning();
      final adapter = RecoverBullWalletAdapter(
        _Wallets(),
        settings,
        Secrets(
          authority: unlockedSessionAuthority(),
          scratchDirectory: () async => scratch.path,
        ),
        provisioning,
      );
      final result = await adapter.restoreDefaults(
        VaultContext(
          fingerprint: Fingerprint('73c5da0a'),
          network: BitcoinNetwork.regtest,
        ),
        wholeInstallationViewForTesting(),
      );
      expect(result, isA<Err<VaultContext, RecoverBullFailure>>());
      if (enabled) {
        expect(
          storage.reads,
          greaterThan(0),
          reason: 'The supported network reaches real custody lookup',
        );
      } else {
        expect(
          storage.reads,
          0,
          reason: 'Authorization is required before custody lookup',
        );
      }
      verifyZeroInteractions(provisioning);
    });
  }

  test('a view switch before provisioning creates no wallet', () async {
    final scratch = await Directory.systemTemp.createTemp('recoverbull-view-');
    addTearDown(() => scratch.delete(recursive: true));
    FakeSecureStoragePlatform().install();
    final fixture = await VaultInventoryFixture.open(parent: scratch);
    final secrets = Secrets(
      authority: fixture.authority,
      scratchDirectory: () async => scratch.path,
    );
    expect(
      await secrets.import(
        words: '${'abandon ' * 11}about'.split(' '),
        language: Language.english,
      ),
      isA<Ok>(),
    );
    await fixture.add(Fingerprint('73c5da0a'));
    final view = _ClosingView();
    final settings = _Settings();
    when(settings.readDeveloperEnvironment).thenAnswer((_) async {
      // The session moves to another view while preferences are read.
      view.open = false;
      return Ok((
        environment: Environment.mainnet,
        isSuperuser: null,
        isDevModeEnabled: null,
      ));
    });
    final provisioning = _Provisioning();
    final adapter = RecoverBullWalletAdapter(
      _Wallets(),
      settings,
      secrets,
      provisioning,
    );

    final result = await adapter.restoreDefaults(
      VaultContext(
        fingerprint: Fingerprint('73c5da0a'),
        network: BitcoinNetwork.mainnet,
      ),
      view,
    );

    expect(
      result,
      isA<Err<VaultContext, RecoverBullFailure>>().having(
        (result) => result.failure,
        'failure',
        isA<VaultContextChangedFailure>(),
      ),
    );
    verifyZeroInteractions(provisioning);
  });
}

/// A captured view the session leaves when [open] turns false.
final class _ClosingView implements RecoverBullView {
  var open = true;

  @override
  bool get isCurrent => open;

  @override
  Future<Result<bool, RecoverBullFailure>> holdsSeed(
    Fingerprint fingerprint,
  ) async => const Ok(true);

  @override
  Future<Result<bool, RecoverBullFailure>> holdsWholeInstallation() async =>
      const Ok(true);
}
