import 'dart:async';

import 'package:ark/funding.dart' show ArkFundingSigningGuard;
import 'package:bull_payjoin/bull_payjoin.dart';
import 'package:bull_payjoin/migration.dart';
import 'package:bull_payjoin/setup.dart';
import 'package:fees/fees.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:get_it/get_it.dart';
import 'package:legacy_storage/coordination.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart';
import 'package:sync/sync.dart';
import 'package:sync/inventory.dart' show SecretsWalletCatalog;
import 'package:sync/write.dart';

import '../../transactions.dart';
import 'payjoin_blockchain_adapter.dart';
import 'payjoin_broadcast_wallet.dart';
import 'payjoin_transaction_adapter.dart';
import 'payjoin_wallet_adapter.dart';
import 'secrets_payjoin_view_scope.dart';

void mountPayjoin(
  GetIt locator, {
  bool startRecovery = true,
  @visibleForTesting RegtestHostProfile? Function()? regtestHostProfileResolver,
}) {
  final runtime = RecoverablePayjoin(() async {
    // One engine serves every network and the ordinary and the targeted pass
    // of every session. The regtest operators are a per-build constant: a
    // hosted or untrusted stack only makes regtest operations unavailable,
    // and never falls back to the production directories.
    RegtestHostProfile? regtestHostProfile;
    try {
      regtestHostProfile =
          (regtestHostProfileResolver ??
          () => RegtestHostProfile.forNetwork(NetworkEnv.regtest))();
    } on ArgumentError {
      // Regtest is unavailable on this build, exactly as for an incomplete
      // hosted profile. Do not let its configuration revoke the shared
      // mainnet and testnet runtime.
      regtestHostProfile = null;
    }
    // It is built on the first pass, so a Payjoin open that never syncs does
    // not resolve the native writer; every call resolves its descriptor from
    // the catalog.
    ForegroundWalletSynchronization? openedWalletSync;
    ForegroundWalletSynchronization walletSync() =>
        openedWalletSync ??= ForegroundWalletSynchronization(
          locator<ElectrumSync>(),
          native: locator<WalletNativeRuntime>(),
        );
    final admission = locator<RuntimeAdmission>();
    final recoveryCatalog = SecretsWalletCatalog.recovery(
      locator<SecretsInventory>(),
    );
    Future<Result<PublicWalletDescriptor, SyncFailure>> descriptorOf(
      WalletKey key,
    ) => recoveryCatalog.find(key);
    return openPayjoin(
      regtestHostProfile: regtestHostProfile,
      admission: admission,
      cutover: locator<PayjoinCutover>(),
      wallet: PayjoinWalletAdapter(
        locator<Secrets>(),
        locator<WalletNativeRuntime>().wallet,
        (key) async =>
            (await locator<WalletNativeRuntime>().spendStatus(key))
                .fold((value) => value, (_) => BitcoinSpendStatus.unavailable),
        locator<SecretsInventory>(),
        locator<ArkFundingSigningGuard>(),
      ),
      blockchain: AppPayjoinBlockchainAdapter(
        locator<WalletConnectionPort>(),
        locator<BroadcastObservationFollowUp>().wrap(
          (
            id,
            transaction, {
            required network,
            built,
            owner,
            replacing,
          }) async => switch (payjoinBroadcastWallet(
            await locator<SecretsInventory>().readRecoveryWallet(id),
          )) {
            Ok(:final value)
                when owner != null && built == null && replacing == null =>
              locator<WalletNativeRuntime>().broadcastPayjoinRecovery(
                value,
                transaction,
                network: network,
                owner: owner,
                recoveryCatalog: recoveryCatalog,
              ),
            Ok() => const Err(SyncNotFoundFailure()),
            Err(:final failure) => Err(failure),
          },
        ),
      ),
      fees: locator<Fees>().payjoin,
      transactions: AppPayjoinTransactionAdapter(
        locator<SecretsInventory>(),
        locator<Transactions>(),
        readWallet: locator<SecretsInventory>().readRecoveryWallet,
        readRecoveryTransaction: (key, id) async {
          final history = await locator<WalletNativeRuntime>().recoveryHistory(
            key,
            recoveryCatalog,
          );
          return history.fold(
            (transactions) =>
                transactions.any((transaction) => transaction.txid == id),
            (_) => null,
          );
        },
        synchronize: (key) async => switch (await descriptorOf(key)) {
          Ok(:final value) => walletSync().execute(value),
          Err(:final failure) => Err(failure),
        },
        synchronizeTargeted: (key, targets) async =>
            switch (await descriptorOf(key)) {
              Ok(:final value) => walletSync().executeTargeted(
                value,
                targets: targets,
              ),
              Err(:final failure) => Err(failure),
            },
        finished: locator<ElectrumSync>().finished.map((event) => event.key),
        protectSpend: (id, txid) async =>
            switch (await locator<SecretsInventory>().readRecoveryWallet(id)) {
              Ok(:final value) =>
                (await locator<WalletNativeRuntime>().protectObservedSpend(
                  WalletKey(id: value.id, network: value.network),
                  txid,
                  recoveryCatalog: recoveryCatalog,
                )).fold((protected) => protected, (_) => false),
              Err() => false,
            },
      ),
      labels: locator<PayjoinLabelsPort>(),
      admitInputs:
          ({
            required walletId,
            required network,
            required inputs,
            required sessionId,
            required persist,
          }) async =>
              switch (await locator<WalletNativeRuntime>().reservePayjoinInputs(
                WalletKey(id: walletId, network: network),
                inputs: inputs,
                sessionId: sessionId,
                persist: persist,
              )) {
                Ok() => const Ok(null),
                Err(:final failure) => Err(
                  PayjoinSpendBlockedFailure(busy: failure is SyncBusyFailure),
                ),
              },
      log: const AppPayjoinLogAdapter(),
      codec: const AppPayjoinCodecAdapter(),
    );
  });
  _registerRoles(locator, runtime.payjoin);
  locator.registerSingleton<PayjoinLifecycle>(
    runtime,
    dispose: (value) => value.dispose(),
  );

  // Opening the package database and resuming sessions must not delay
  // runApp. Background isolates (workmanager handler) register the roles
  // but must NOT start recovery: the engine's own invariant is that only
  // the foreground composition root resumes sessions.
  if (startRecovery) {
    unawaited(
      Future<void>(() async {
        await runtime.resume();
      }),
    );
  }
}

void _registerRoles(GetIt locator, Payjoin payjoin) {
  // Callers see the sessions of the open view's wallets only; the engine,
  // its poller and its recovery keep every session running.
  final scoped = payjoin.scopedTo(
    SecretsPayjoinView(
      () => locator.isRegistered<SecretsInventory>()
          ? locator<SecretsInventory>().viewScope.capture()
          : null,
    ),
  );
  locator.registerSingleton<Payjoin>(scoped);
  locator.registerSingleton<PayjoinSender>(scoped.sender);
  locator.registerSingleton<PayjoinReceiver>(scoped.receiver);
  locator.registerSingleton<PayjoinSessions>(scoped.sessions);
  locator.registerSingleton<PayjoinPolicyAccess>(scoped.policy);
  locator.registerSingleton<PayjoinDiagnostics>(scoped.diagnostics);
  // Sync reads the reservations of every session, hidden ones included,
  // through the owner's own sessions role.
  locator.registerSingleton<InputReservationPort>(
    PayjoinInputReservationAdapter(payjoin.sessions),
  );
}
