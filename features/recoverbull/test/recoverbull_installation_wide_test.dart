import 'dart:io';

import 'package:bull_recoverbull/src/data/secrets_vault_repository.dart';
import 'package:bull_recoverbull/src/domain/entities/vault_context.dart';
import 'package:bull_recoverbull/src/domain/recoverbull_failure.dart';
import 'package:bull_recoverbull/src/domain/recoverbull_wallet_port.dart';
import 'package:bull_recoverbull/src/domain/usecases/check_recoverbull_available_usecase.dart';
import 'package:bull_recoverbull/src/domain/usecases/create_vault_usecase.dart';
import 'package:bull_recoverbull/src/domain/usecases/restore_vault_usecase.dart';
import 'package:bull_recoverbull/src/domain/usecases/test_vault_usecase.dart';
import 'package:bull_recoverbull/src/public/recoverbull_facade.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart' as custody;
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';

final class _NoWallet implements RecoverBullWalletPort {
  var reads = 0;

  @override
  Future<Result<VaultContext?, RecoverBullFailure>> currentDefault() async {
    reads++;
    return const Ok(null);
  }

  @override
  Future<Result<VaultContext, RecoverBullFailure>> restoreDefaults(
    VaultContext requested,
  ) async => Ok(requested);
}

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('recoverbull-r3-');
  });

  tearDown(() => directory.delete(recursive: true));

  Future<(RecoverBullFacade, _NoWallet)> facadeFor({
    required bool protected,
  }) async {
    final opened = await openInventoryForTesting(
      directory,
      protected: protected,
    );
    addTearDown(opened.close);
    final vaults = SecretsVaultRepository(
      custody.Secrets(
        authority: unlockedSessionAuthority(),
        scratchDirectory: () async => directory.path,
      ),
    );
    final wallets = _NoWallet();
    return (
      RecoverBullFacade(
        CreateVaultUsecase(vaults, wallets),
        TestVaultUsecase(vaults, wallets),
        RestoreVaultUsecase(vaults, wallets),
        null,
        null,
        null,
        null,
        null,
        null,
        null,
        null,
        CheckRecoverBullAvailableUsecase(
          opened.inventory.installationWideStores,
        ),
      ),
      wallets,
    );
  }

  Matcher refused() => isA<Err<Object?, RecoverBullFailure>>().having(
    (err) => err.failure,
    'failure',
    isA<RecoverBullUnavailableFailure>(),
  );

  test('a PIN turns RecoverBull off only in a build with multiple views '
      '(R3)', () async {
    final (facade, wallets) = await facadeFor(protected: true);

    expect(await facade.available(), !multiViewSupported);
    final results = [
      await facade.create(),
      await facade.settings(),
      await facade.checkServer(),
      await facade.backupWarningNeeded(),
      await facade.backupProjection(Fingerprint('73c5da0a')),
    ];
    if (multiViewSupported) {
      expect(results, everyElement(refused()));
      expect(wallets.reads, 0, reason: 'a refused create reads no wallet');
    } else {
      expect(results, everyElement(isNot(refused())));
      expect(wallets.reads, 1, reason: 'a release build still creates');
    }
  });

  test('without a PIN RecoverBull stays available in every build', () async {
    final (facade, _) = await facadeFor(protected: false);

    expect(await facade.available(), isTrue);
    expect(await facade.settings(), isNot(refused()));
  });
}
