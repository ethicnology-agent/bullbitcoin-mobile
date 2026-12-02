import 'package:bull_ark/bull_ark.dart' show ArkAccountsFacade;
import 'package:primitives/primitives.dart';
import 'package:silent/setup.dart' show ReadSilentFingerprint;
import 'package:silent/silent.dart' show Silent;
import 'package:views/setup.dart' show LinkedAccount, LinkedAccountKind;

/// Composes, from the published capabilities of Silent Payments and Ark, the
/// accounts Mirage shows under the seed they derive from. A feature that is
/// unavailable here (network capability, not set up, not mounted, or a read
/// that fails) contributes nothing. Whether views are protected, which turns
/// these installation-wide stores off, is decided by the views feature.
Future<List<LinkedAccount>> readViewLinkedAccounts({
  required Silent? silent,
  required ReadSilentFingerprint readSilentSeed,
  required ArkAccountsFacade? ark,
  required Future<BitcoinNetwork?> Function() readNetwork,
}) async => [
  ...await _silentPayments(silent, readSilentSeed),
  ...await _ark(ark, readNetwork),
];

Future<List<LinkedAccount>> _silentPayments(
  Silent? silent,
  ReadSilentFingerprint readSeed,
) async {
  if (silent == null) return const [];
  if (await silent.isFeatureEnabled() case Ok(value: true)) {
    if (await silent.isSetUp() case Ok(value: true)) {
      if (await silent.network() case Ok(value: final network?)) {
        if (await readSeed(network) case Ok(value: final parent?)) {
          return [
            LinkedAccount(
              parent: parent,
              kind: LinkedAccountKind.silentPayments,
            ),
          ];
        }
      }
    }
  }
  return const [];
}

Future<List<LinkedAccount>> _ark(
  ArkAccountsFacade? ark,
  Future<BitcoinNetwork?> Function() readNetwork,
) async {
  if (ark == null) return const [];
  final network = await readNetwork();
  if (network == null ||
      !NetworkCapabilities.supports(network, NetworkCapability.ark)) {
    return const [];
  }
  return switch (await ark.listEnabled(network)) {
    Ok(:final value) => [
      for (final parent in {for (final account in value) account.parent})
        LinkedAccount(parent: parent, kind: LinkedAccountKind.ark),
    ],
    Err() => const [],
  };
}
