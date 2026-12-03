import 'dart:io';

import 'package:bull_payjoin/bull_payjoin.dart';
import 'package:bull_recoverbull/migration.dart'
    show RecoverBullCutover, RecoverBullFailure;
import 'package:bull_recoverbull/storage.dart';
import 'package:get_it/get_it.dart';
import 'package:legacy_storage/coordination.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart';
import 'package:signers/storage.dart';
import 'package:secrets/custody.dart';
import 'package:swaps/order_swaps.dart';
import 'package:swaps/swaps.dart';

/// Mounts the authorized catalog and the wallet properties of other owners.
/// The caller owns [admission] and closes it if composition fails.
Future<Result<SecretsInventory, Failure>> openWalletInventory(
  GetIt services, {
  required RuntimeAdmission admission,
  required LegacySource legacy,
  required SessionAuthority authority,
  required File inventoryFile,
  required File signersFile,
  required DatabaseKeys signerKeys,
  required RecoverBullCutover recoverBull,
}) async {
  // RecoverBull opens first: the inventory takes its backup verifier at open,
  // so the verifier exists before the capability does and nothing can bind or
  // replace it afterwards. That one instance is registered as the foreground's
  // only proof of a backup, for protection and for deletion alike.
  final backups = await RecoverBullWalletBackups.open(
    cutover: recoverBull,
    admission: admission,
    legacy: legacy,
  );
  if (backups case Err(:final failure)) return Err(failure);
  final mainBackups =
      (backups as Ok<RecoverBullWalletBackups, RecoverBullFailure>).value;
  services.registerSingleton(mainBackups, dispose: (value) => value.close());
  // One reading of "is this secret backed up" for the whole foreground: the
  // inventory's protection gate and seed deletion judge the same evidence, so
  // a seed can never be deletable while unprotectable, or the reverse.
  final backupVerification = RecoverBullBackupVerification(
    backups: mainBackups,
  );
  services.registerSingleton(backupVerification);
  final openedInventory = await SecretsInventory.open(
    file: inventoryFile,
    admission: admission,
    authority: authority,
    backupVerification: backupVerification,
    viewWalletDependencies: (visible, departing) async {
      if (!services.isRegistered<PayjoinSessions>()) {
        return CustodyHold.unknown;
      }
      final payjoin = await payjoinDeletionHold(
        services<PayjoinSessions>(),
        departing,
      );
      if (payjoin != CustodyHold.none) return payjoin;
      if (!services.isRegistered<Swaps>() ||
          !services.isRegistered<OrderSwaps>()) {
        return CustodyHold.unknown;
      }
      return services<Swaps>().viewDeletionHold(
        services<OrderSwaps>(),
        visible,
        departing,
      );
    },
  );
  if (openedInventory case Err(:final failure)) return Err(failure);
  final inventory =
      (openedInventory as Ok<SecretsInventory, DatabaseOpenFailure>).value;
  services.registerSingleton(inventory, dispose: (value) => value.close());
  services.registerSingleton<WalletInventory>(inventory);

  final signers = await SignerDevices.open(
    file: signersFile,
    admission: admission,
    keys: signerKeys,
  );
  if (signers case Err(:final failure)) return Err(failure);
  final signerDevices =
      (signers as Ok<SignerDevices, SignerDeviceFailure>).value;
  services.registerSingleton(signerDevices);
  services.registerLazySingleton(
    () => RecoverBullWalletProperties(backups: mainBackups),
  );
  // RegisteredWallet is the only catalog. Feature stores own its decorations.
  return Ok(inventory);
}

/// An unfinished Payjoin session belongs to its one wallet.
Future<CustodyHold> payjoinDeletionHold(
  PayjoinSessions sessions,
  Set<String> departingWalletIds,
) async {
  for (final walletId in departingWalletIds) {
    switch (await sessions.list(
      PayjoinSessionFilter(walletId: walletId, ongoingOnly: true),
    )) {
      case Err():
        return CustodyHold.unknown;
      case Ok(:final value) when value.isNotEmpty:
        return CustodyHold.held;
      case Ok():
        break;
    }
  }
  return CustodyHold.none;
}
