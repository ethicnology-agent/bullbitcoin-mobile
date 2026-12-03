import 'package:primitives/primitives.dart';
import 'package:secrets/metadata_backup.dart' as secrets;
import 'package:secrets/secrets.dart' show SecretFailure;

import '../domain/backup_metadata_failure.dart';
import '../domain/entities/backup_content.dart';
import '../domain/entities/backup_inventory.dart';
import '../domain/ports/backup_inventory_port.dart';
import '../domain/ports/backup_secrets_port.dart';
import 'backup_metadata_store.dart';

final class MetadataBackupInventory implements BackupInventoryPort {
  final Future<Result<List<secrets.MetadataBackupWallet>, SecretFailure>>
  Function()
  _wallets;

  /// The encrypted journal that keeps each group's installation-stable id,
  /// per view.
  final BackupMetadataStore _store;
  final BackupSecretsPort _secrets;
  final String _defaultBitcoinWalletLabel;
  final String _unnamedWalletLabel;
  final Future<bool> Function(Fingerprint, BitcoinNetwork) _backupVerified;

  MetadataBackupInventory({
    required this._wallets,
    required this._store,
    required this._secrets,
    required this._defaultBitcoinWalletLabel,
    required this._unnamedWalletLabel,
    required this._backupVerified,
  });

  @override
  Future<Result<BackupInventory, BackupMetadataFailure>> read() async {
    try {
      final unsupported = <UnsupportedWallet>[];
      final live = await _secrets.session();
      if (live is! Ok<BackupSessionRef, BackupMetadataFailure>) {
        return const Err(BackupMetadataNotReadyFailure());
      }
      final session = live.value;
      final view = session.view;
      final result = await _wallets();
      if (result is! Ok<List<secrets.MetadataBackupWallet>, SecretFailure>) {
        return const Err(BackupMetadataUnexpectedFailure());
      }
      final groups =
          <(Fingerprint, NetworkEnv), List<secrets.MetadataBackupWallet>>{};
      // Secrets decides, from memberships and descriptor public keys,
      // which wallets are their only holders across all views. A
      // group with a wallet that is not, or that Secrets did not name, is
      // reported and never backed up.
      final exclusive = <BitcoinNetwork, Map<String, WalletExclusivity>>{};
      for (final wallet in result.value) {
        final network = wallet.network;
        if (network is! BitcoinNetwork || exclusive.containsKey(network)) {
          continue;
        }
        final found = await _secrets.exclusivity(session, network);
        if (found
            is! Ok<Map<String, WalletExclusivity>, BackupMetadataFailure>) {
          return Err(
            (found
                    as Err<
                      Map<String, WalletExclusivity>,
                      BackupMetadataFailure
                    >)
                .failure,
          );
        }
        exclusive[network] = found.value;
      }
      // What this view may be told: a key shared with another wallet it lists,
      // or a wallet Secrets did not name.
      bool ambiguous(
        BitcoinNetwork network,
        Iterable<secrets.MetadataBackupWallet> wallets,
      ) => wallets.any(
        (wallet) => exclusive[network]?[wallet.id]?.ambiguous ?? true,
      );
      // The installation-wide safety decision, never shown as a reason.
      bool excluded(
        BitcoinNetwork network,
        Iterable<secrets.MetadataBackupWallet> wallets,
      ) => wallets.any(
        (wallet) => exclusive[network]?[wallet.id]?.exclusive != true,
      );
      for (final wallet in result.value) {
        final network = wallet.network;
        final reference = wallet.secret;
        if (wallet.isWatchOnly) {
          unsupported.add(
            UnsupportedWallet(
              walletId: wallet.id,
              reason: UnsupportedReason.watchOnly,
            ),
          );
        } else if (network == null || reference == null) {
          unsupported.add(
            UnsupportedWallet(
              walletId: wallet.id,
              reason: UnsupportedReason.other,
            ),
          );
        } else {
          (groups[(reference, network.env)] ??= []).add(wallet);
        }
      }
      final inventory = <BackupGroup>[];
      for (final entry in groups.entries) {
        final bitcoin = entry.value
            .where(
              (wallet) =>
                  wallet.network is BitcoinNetwork &&
                  wallet.bitcoinPublicDescriptors.length == 2,
            )
            .toList();
        final liquid = entry.value.where(
          (wallet) => wallet.network is LiquidNetwork,
        );
        final primary =
            bitcoin.where((wallet) => wallet.isDefault).firstOrNull ??
            bitcoin.firstOrNull;
        final network = primary?.network;
        if (primary == null || network is! BitcoinNetwork) {
          unsupported.addAll(
            liquid.map(
              (wallet) => UnsupportedWallet(
                walletId: wallet.id,
                reason: UnsupportedReason.noBitcoinAccount,
              ),
            ),
          );
          continue;
        }
        final (reference, environment) = entry.key;
        final label = primary.label;
        final groupId = await _store.groupId(
          view,
          reference.hex,
          environment.name,
        );
        if (groupId == null) {
          // The foreground owner database has not been prepared yet; never
          // create a second, unowned file for the identity mapping.
          return const Err(BackupMetadataNotReadyFailure());
        }
        inventory.add(
          BackupGroup(
            id: groupId,
            displayName: primary.isDefault
                ? _defaultBitcoinWalletLabel
                : label == null || label.trim().isEmpty
                ? _unnamedWalletLabel
                : label,
            network: network,
            bitcoinWalletIds: [for (final wallet in bitcoin) wallet.id],
            liquidWalletIds: [for (final wallet in liquid) wallet.id],
            bitcoinPublicDescriptors: [
              for (final wallet in bitcoin) ...wallet.bitcoinPublicDescriptors,
            ],
            seedBackupVerified: await _backupVerified(reference, network),
            wallets: [for (final wallet in bitcoin) _account(wallet)],
            secretReference: reference.hex,
            ambiguous: ambiguous(network, bitcoin),
            excluded: excluded(network, bitcoin),
          ),
        );
      }
      return Ok(BackupInventory(groups: inventory, unsupported: unsupported));
    } on Exception {
      return const Err(BackupMetadataUnexpectedFailure());
    }
  }

  static BackupWallet _account(secrets.MetadataBackupWallet wallet) {
    final network = wallet.network as BitcoinNetwork;
    return BackupWallet(
      walletId: wallet.id,
      network: network,
      scriptType: wallet.scriptType ?? ScriptType.bip84,
      externalDescriptor: wallet.bitcoinPublicDescriptors.first,
      internalDescriptor: wallet.bitcoinPublicDescriptors.last,
      label: wallet.label,
      birthday: wallet.birthday,
      watchOnly: wallet.isWatchOnly,
    );
  }
}
