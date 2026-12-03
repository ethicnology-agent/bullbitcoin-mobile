import 'package:silent/src/domain/usecases/get_sp_feature_gate_usecase.dart';

import 'dart:async';

import 'package:silent/src/domain/usecases/get_sp_secret_usecase.dart';
import 'package:silent/src/domain/usecases/resolve_sp_instance_usecase.dart';
import 'package:silent/src/domain/entities/sp_backend_kind.dart';
import 'package:silent/src/domain/entities/sp_backend_defaults.dart';
import 'package:silent/src/domain/entities/sp_coin.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/entities/sp_notification.dart';
import 'package:silent/src/domain/entities/sp_payment.dart';
import 'package:silent/src/domain/entities/sp_recipient.dart';
import 'package:silent/src/domain/entities/sp_tx_draft.dart';
import 'package:silent/src/domain/ports/sp_account_files_port.dart';
import 'package:silent/src/domain/ports/silent_view_scope.dart';
import 'package:silent/src/domain/ports/sp_payments_port.dart';
import 'package:silent/src/domain/ports/sp_scan_control_port.dart';
import 'package:silent/src/domain/ports/sp_scan_port.dart';
import 'package:silent/src/domain/repositories/sp_account_repository.dart';
import 'package:silent/src/domain/repositories/sp_auto_scan_repository.dart';
import 'package:silent/src/domain/ports/sp_backend_probe_port.dart';
import 'package:silent/src/domain/repositories/sp_backend_config_repository.dart';
import 'package:silent/src/domain/entities/sp_backend_config.dart';
import 'package:silent/src/domain/entities/sp_balance.dart';
import 'package:silent/src/domain/sp_config.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/entities/sp_notif_log.dart';
import 'package:silent/src/domain/entities/sp_update.dart';
import 'package:silent/src/domain/entities/sp_wallet.dart';
import 'package:mocktail/mocktail.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/testing.dart';

/// Shared mocktail doubles + builders for the SP domain use case tests. The use
/// case tests need `verify()` on collaborator calls, so they mock these two
/// (rather than use the in-memory fakes above). Kept here so the declarations
/// and fixture values live once instead of being copy-pasted per file.
class MockSpAccountRepository extends Mock
    implements
        SpAccountRepository,
        SpAccountFilesPort,
        SpScanPort,
        SpScanControlPort,
        SpPaymentsPort {}

/// Every account resolves through the mocked [execute], owned by [testSpOwner],
/// so a test stubs and verifies the secret lookup in one place.
class MockGetSpSecretUsecase extends Mock implements GetSpSecretUsecase {
  @override
  Future<Result<Fingerprint, SilentFailure>> defaultOwner(
    BitcoinNetwork network,
  ) async => Ok(testSpOwner);

  @override
  Future<Result<Secret, SilentFailure>> forOwner(
    Fingerprint owner,
    BitcoinNetwork network,
  ) => execute(network);
}

/// A real handle over an in-memory keystore: `Secret` is final, so it cannot
/// be mocked, and a handle carries no words anyway.
Future<Secret> spSecret() async {
  FakeSecureStoragePlatform().install();
  final secrets = Secrets(
    authority: unlockedSessionAuthority(),
    scratchDirectory: () async => '/tmp',
  );
  final imported = await secrets.import(
    words: [...List.filled(11, 'abandon'), 'about'],
    language: Language.english,
  );
  return (imported as Ok<Secret, SecretFailure>).value;
}

SpBackendConfig spBackendConfig({
  BitcoinNetwork network = BitcoinNetwork.regtest,
  String blindbitUrl = 'http://blindbit.example',
  String electrumUrl = 'tcp://electrum.example:50001',
}) => SpBackendConfig(
  network: network,
  blindbitUrl: blindbitUrl,
  electrumUrl: electrumUrl,
);

SilentWallet spWallet({
  BitcoinNetwork? network = BitcoinNetwork.mainnet,
  String spAddress = 'sp1qexample',
  Sats? confirmedSat,
  Sats? totalUnifiedSat,
  bool isScanning = false,
  bool hasPendingScan = false,
  bool isPendingScanPaused = false,
  int? lastScannedHeight,
}) {
  final balance = SilentBalance(
    confirmedSat: confirmedSat ?? Sats.fromInt(10),
    totalUnifiedSat: totalUnifiedSat ?? Sats.fromInt(20),
  );
  // The exact regression suite also runs against the pre-provenance API.
  try {
    return Function.apply(SilentWallet.new, const [], {
      #network: network,
      #spAddress: spAddress,
      #balance: balance,
      #isScanning: isScanning,
      #hasPendingScan: hasPendingScan,
      #isPendingScanPaused: isPendingScanPaused,
      #lastScannedHeight: lastScannedHeight,
    }) as SilentWallet;
  } on NoSuchMethodError {
    return SilentWallet(
      spAddress: spAddress,
      balance: balance,
      isScanning: isScanning,
      lastScannedHeight: lastScannedHeight,
    );
  }
}

/// In-memory fake of [SpAccountRepository]. The repo-rule prefers fakes over
/// mocks for a datasource/repository: this behaves like a set-up, non-revoked
/// session and, crucially, counts every [scanOnce] call so a test can assert
/// exactly when a scan is and is not triggered.
///
/// Toggle [hasSessionValue] / [sentinel] to model a fresh, revoked, or
/// not-yet-established wallet. All async reads default to `Ok`.
class FakeSpAccountRepository
    implements
        SpAccountRepository,
        SpAccountFilesPort,
        SpScanPort,
        SpScanControlPort,
        SpPaymentsPort {
  FakeSpAccountRepository({
    SilentWallet? wallet,
    this.hasSessionValue = true,
    this.sentinel = false,
    this.accountDir = true,
    this.networkValue = BitcoinNetwork.regtest,
  }) : _wallet =
           wallet ??
           SilentWallet(
             spAddress: 'sp1qfake',
             balance: SilentBalance(
               confirmedSat: Sats.zero,
               totalUnifiedSat: Sats.zero,
             ),
             isScanning: false,
           );

  SilentWallet _wallet;
  bool hasSessionValue;
  bool sentinel;
  bool accountDir;
  BitcoinNetwork? networkValue;

  /// How many times the Rust scan was reached. Stays 0 unless the user
  /// explicitly triggers a scan.
  int scanOnceCount = 0;

  /// Start height of the most recent scan, so a test can assert where it began.
  int? lastScanStartHeight;

  /// Live tip returned by [currentBlockHeight].
  int currentBlockHeightValue = 0;

  /// Model a live tip read that fails (no session, dead FFI).
  bool currentBlockHeightShouldFail = false;

  /// When set, [currentBlockHeight] returns this future instead, so a test can
  /// hold the read open (timeout and cancellation cases).
  Future<Result<int, SilentFailure>>? currentBlockHeightOverride;

  /// How many times a live session was created (setup / reconstruct).
  int createCount = 0;

  /// Model a create/wipe that fails on disk (used by the setup use case tests).
  bool createShouldFail = false;
  bool wipeShouldFail = false;

  final _notifications = StreamController<SpNotification>.broadcast();
  final _updates = StreamController<SilentUpdate>.broadcast();
  final _notifLog = StreamController<SpNotifLogLine>.broadcast();

  void emitNotification(SpNotification n) => _notifications.add(n);

  Future<void> disposeStreams() async {
    await _notifications.close();
    await _updates.close();
    await _notifLog.close();
  }

  @override
  Future<Result<void, SilentFailure>> createFromSecret({
    required BitcoinNetwork network,
    required Secret secret,
    required String blindbitUrl,
    required String electrumUrl,
    int fetchConcurrencyFactor = SpConfig.defaultFetchConcurrencyFactor,
    int matchConcurrencyFactor = SpConfig.defaultMatchConcurrencyFactor,
    int minScanAmountSat = SpConfig.defaultMinScanAmountSat,
  }) async {
    if (createShouldFail) {
      return const Err(SilentUnexpected('SP account create failed'));
    }
    createCount++;
    hasSessionValue = true;
    return const Ok(null);
  }

  @override
  Future<Result<void, SilentFailure>> dispose() async {
    hasSessionValue = false;
    return const Ok(null);
  }

  @override
  bool get hasSession => hasSessionValue;

  @override
  bool get teardownInProgress => false;

  @override
  void beginTeardown() {}

  @override
  void endTeardown() {}

  @override
  Future<Result<bool, SilentFailure>> accountDirExists() async =>
      Ok(accountDir);

  @override
  Future<Result<void, SilentFailure>> writeRevokedSentinel({
    bool skipIfPresent = false,
  }) async {
    sentinel = true;
    return const Ok(null);
  }

  @override
  Future<Result<bool, SilentFailure>> backupAccountDir({
    required Fingerprint owner,
  }) async => const Ok(false);

  @override
  Future<Result<bool, SilentFailure>> restoreAccountDir() async =>
      const Ok(false);

  @override
  Future<Result<void, SilentFailure>> discardBackup() async => const Ok(null);

  @override
  Future<Result<bool, SilentFailure>> adoptNewestBackup({
    required Fingerprint owner,
  }) async => const Ok(false);

  int orphanBackupDeletes = 0;

  /// Whether a recreate backup sits next to the account dir.
  bool hasBackupDirs = false;

  /// The seed those backups are recorded for; null when unrecorded.
  Fingerprint? backupOwner;

  @override
  Future<Result<bool, SilentFailure>> hasBackups({Fingerprint? owner}) async =>
      Ok(
        hasBackupDirs &&
            (owner == null || backupOwner == null || owner == backupOwner),
      );

  bool backupDeleteShouldFail = false;

  @override
  Future<Result<void, SilentFailure>> deleteOrphanBackups({
    required Fingerprint owner,
  }) async {
    orphanBackupDeletes++;
    if (backupDeleteShouldFail) {
      return const Err(SilentUnexpected('backup delete failed on disk'));
    }
    if (backupOwner == null || owner == backupOwner) hasBackupDirs = false;
    return const Ok(null);
  }

  @override
  Future<Result<bool, SilentFailure>> hasRevokedSentinel() async =>
      Ok(sentinel);

  @override
  Future<Result<void, SilentFailure>> deleteAccountDir() async {
    if (wipeShouldFail) {
      return const Err(SilentUnexpected('account dir delete failed on disk'));
    }
    accountDir = false;
    sentinel = false;
    return const Ok(null);
  }

  @override
  Result<SilentWallet, SilentFailure> snapshot() => Ok(_wallet);

  @override
  Result<SilentBalance, SilentFailure> balance() => Ok(_wallet.balance);

  @override
  bool get isScanningCached => _wallet.isScanning;

  @override
  Future<Result<String, SilentFailure>> generateTaprootAddress() async =>
      const Ok<String, SilentFailure>('bcrt1pfake');

  @override
  Future<Result<List<SpPayment>, SilentFailure>> history() async =>
      const Ok<List<SpPayment>, SilentFailure>(<SpPayment>[]);

  @override
  Future<Result<List<SpCoin>, SilentFailure>> coins() async =>
      const Ok<List<SpCoin>, SilentFailure>(<SpCoin>[]);

  /// How many times the missing tx times were restamped.
  int restampCount = 0;

  @override
  Result<void, SilentFailure> restampMissingTimestamps() {
    restampCount++;
    return const Ok(null);
  }

  /// Revision reported for [scanRevision]. Bump it to model a session recycle
  /// or a scan-state change between a caller's decision and its launch.
  int scanRevisionValue = 0;

  /// Admissions refused because the state moved on since they were decided.
  int automaticRefusals = 0;

  /// Runs at the top of [scanOnce], before the admission check: models a
  /// session recycle or a scan-state change landing between the caller's
  /// decision and its launch.
  void Function()? beforeScanOnce;

  @override
  int get scanRevision => scanRevisionValue;

  @override
  bool canRetryAutomaticScan = false;

  void setScanSnapshot(SilentWallet wallet) => _wallet = wallet;

  @override
  Future<Result<void, SilentFailure>> scanOnce({
    int? startHeight,
    SpAutomaticScanAdmission? automatic,
    bool Function()? stillCurrent,
  }) async {
    beforeScanOnce?.call();
    if (stillCurrent?.call() == false) {
      return const Err(SilentUnexpected('scan requested by a stale view'));
    }
    // Same admission the live repository applies, so a test that moves the
    // state must see the scan refused rather than merely unrecorded.
    if (automatic != null &&
        (automatic.revision != scanRevisionValue ||
            _wallet.isPendingScanPaused)) {
      automaticRefusals++;
      return const Ok<void, SilentFailure>(null);
    }
    scanOnceCount++;
    lastScanStartHeight = startHeight;
    return const Ok<void, SilentFailure>(null);
  }

  @override
  Future<Result<void, SilentFailure>> stopScan() async => const Ok(null);

  @override
  Future<Result<void, SilentFailure>> clearScanState() async {
    _wallet = _withWallet(hasPendingScan: false, isPendingScanPaused: false);
    return const Ok<void, SilentFailure>(null);
  }

  /// How many times the listener was restarted.
  int restartElectrumCount = 0;

  @override
  Future<Result<void, SilentFailure>> restartElectrum() async {
    restartElectrumCount++;
    return const Ok(null);
  }

  /// Replace the snapshot the port reports, for the scan policy tests.
  void setWalletForTest(SilentWallet wallet) => _wallet = wallet;

  // Keeps every field this helper does not override: a test that flips the
  // scanning flag must not silently drop the pending-scan marker.
  SilentWallet _withWallet({
    bool? isScanning,
    bool? hasPendingScan,
    bool? isPendingScanPaused,
  }) => SilentWallet(
    network: _wallet.network,
    spAddress: _wallet.spAddress,
    balance: _wallet.balance,
    isScanning: isScanning ?? _wallet.isScanning,
    hasPendingScan: hasPendingScan ?? _wallet.hasPendingScan,
    isPendingScanPaused: isPendingScanPaused ?? _wallet.isPendingScanPaused,
    lastScannedHeight: _wallet.lastScannedHeight,
  );

  /// Model a scan already in flight, which owns the session.
  void setScanningForTest(bool isScanning) {
    _wallet = _withWallet(isScanning: isScanning);
  }

  @override
  Result<int, SilentFailure> minBirthdayHeight() => const Ok(0);

  @override
  Future<Result<SilentTxDraft, SilentFailure>> preparePsbt({
    required List<SilentRecipient> recipients,
    required BigInt feerateSatVb,
  }) async => const Err<SilentTxDraft, SilentFailure>(
    SilentUnexpected('not supported in fake'),
  );

  @override
  Future<Result<String, SilentFailure>> finalizeSignBroadcast({
    required SilentTxDraft draft,
    required bool Function() mayBroadcast,
  }) async => const Err<String, SilentFailure>(
    SilentUnexpected('not supported in fake'),
  );

  @override
  Result<BitcoinNetwork?, SilentFailure> network() => Ok(networkValue);

  /// Tip reported to the scan policy; null models "header store has not said".
  int? chainTipValue;

  @override
  int? chainTip() => chainTipValue;

  @override
  Future<Result<int, SilentFailure>> currentBlockHeight() async {
    final override = currentBlockHeightOverride;
    if (override != null) return override;
    if (currentBlockHeightShouldFail) {
      return const Err(SilentUnexpected('no live session'));
    }
    return Ok(currentBlockHeightValue);
  }

  @override
  Stream<SpNotification> get notifications => _notifications.stream;

  @override
  List<SpNotifLogLine> get notificationLog => const <SpNotifLogLine>[];

  @override
  Stream<SpNotifLogLine> get notificationLogStream => _notifLog.stream;

  @override
  Stream<SilentUpdate> get updates => _updates.stream;

  @override
  void notifySetupChanged() => _updates.add(const SilentSetupChanged());

  @override
  void notifyBalanceChanged(Sats totalUnifiedSat) =>
      _updates.add(SilentBalanceChanged(totalUnifiedSat));

  void notifyChainTipChanged(int tip) =>
      _updates.add(SilentChainTipChanged(tip));
}

/// In-memory fake of [SpBackendConfigRepository]. Holds one config and its
/// owner; [fetch] returns it (or `Ok(null)` when absent). Set [failFetch] to
/// model a corrupt stored config.
class FakeSpBackendConfigRepository implements SpBackendConfigRepository {
  bool _isSetUp = false;

  @override
  bool get isSetUpNow => _isSetUp;

  @override
  void setIsSetUpNow({required bool isSetUp}) => _isSetUp = isSetUp;

  @override
  int setUpGeneration = 0;

  @override
  void invalidateSetUpNow() {
    setUpGeneration++;
    _isSetUp = false;
  }

  SpBackendConfig? _config;

  /// The seed the stored instance belongs to; null for a legacy record.
  Fingerprint? owner;

  /// Whether a revoke has marked the stored instance.
  bool revoked = false;

  @override
  Future<Result<bool, SilentFailure>> markRevoked() async {
    if (readShouldFail) return const Err(SilentUnexpected('mark failed'));
    if (_config == null) return const Ok(false);
    revoked = true;
    return const Ok(true);
  }

  /// Model a corrupt stored config: callers fold this to "not configured".
  bool failFetch = false;

  /// Model the storage read itself failing (a locked keystore). Kept apart from
  /// [failFetch]: this one must never read as "no wallet".
  bool readShouldFail = false;

  /// Model a save that fails on disk (used by the setup use case tests).
  bool saveShouldFail = false;

  int deleteCount = 0;

  @override
  Future<Result<void, SilentFailure>> save(SpBackendConfig config) async {
    if (saveShouldFail) {
      return const Err(SilentUnexpected('save failed on disk'));
    }
    _config = config;
    return const Ok(null);
  }

  @override
  Future<Result<void, SilentFailure>> saveOwned(
    SpBackendConfig config,
    Fingerprint owner,
  ) async {
    if (saveShouldFail) {
      return const Err(SilentUnexpected('save failed on disk'));
    }
    _config = config;
    this.owner = owner;
    revoked = false;
    return const Ok(null);
  }

  @override
  Future<Result<bool, SilentFailure>> claim(
    Fingerprint owner, {
    required Future<bool> Function() stillProvable,
  }) async {
    if (readShouldFail) return const Err(SilentUnexpected('claim failed'));
    if (failFetch || _config == null || this.owner != null) {
      return const Ok(false);
    }
    if (!await stillProvable()) return const Ok(false);
    this.owner = owner;
    return const Ok(true);
  }

  @override
  Future<Result<SpBackendConfig?, SilentFailure>> fetch() async =>
      switch (await fetchStored()) {
        Ok(:final value) => Ok(value?.config),
        Err(:final failure) => Err(failure),
      };

  @override
  Future<Result<SpStoredBackend?, SilentFailure>> fetchStored() async {
    if (readShouldFail) {
      return const Err(SilentUnexpected('config read failed'));
    }
    if (failFetch) {
      return const Err(SilentConfigInvalid('corrupt stored config'));
    }
    final config = _config;
    return Ok(
      config == null ? null : (config: config, owner: owner, revoked: revoked),
    );
  }

  @override
  Future<Result<void, SilentFailure>> delete() async {
    deleteCount++;
    _config = null;
    owner = null;
    revoked = false;
    return const Ok(null);
  }
}

/// The seed the test defaults resolve to.
final testSpOwner = Fingerprint('73c5da0a');

/// In-memory [SilentViewScope]. By default the active view is the legacy view
/// and holds every seed, as in an installation without views.
class FakeSilentViewScope implements SilentViewScope {
  /// Seeds the view holds; null holds every seed.
  Set<Fingerprint>? seeds;
  bool legacy;

  /// Whether the active view is the installation's only view.
  bool sole;
  bool failReads = false;

  FakeSilentViewScope({this.seeds, this.legacy = true, bool? sole})
    : sole = sole ?? legacy;

  @override
  Future<Result<bool, SilentFailure>> holdsSeed(Fingerprint fingerprint) async {
    if (failReads) return const Err(SilentUnexpected('view read failed'));
    return Ok(seeds?.contains(fingerprint) ?? true);
  }

  @override
  Future<Result<bool, SilentFailure>> isLegacyView() async {
    if (failReads) return const Err(SilentUnexpected('view read failed'));
    return Ok(legacy);
  }

  @override
  Future<Result<bool, SilentFailure>> isSoleView() async {
    if (failReads) return const Err(SilentUnexpected('view read failed'));
    return Ok(sole);
  }
}

/// The ownership resolver over [configs], for use case tests that do not
/// exercise ownership: a legacy record is adopted by [testSpOwner].
ResolveSpInstanceUsecase resolveSpInstances(
  SpBackendConfigRepository configs, {
  SilentViewScope? view,
  ReadSilentFingerprint? readDefaultFingerprint,
}) => ResolveSpInstanceUsecase(
  configs: configs,
  view: view ?? FakeSilentViewScope(),
  readDefaultFingerprint:
      readDefaultFingerprint ?? (_) async => Ok(testSpOwner),
);

/// In-memory fake of [SpBackendProbePort]. Connecting always succeeds; the
/// regtest fetch resolves to whatever the test set.
class FakeSpBackendProbe implements SpBackendProbePort {
  /// What the regtest fetch resolves to. Left null it fails, which is what the
  /// tests that never take the regtest branch want.
  Result<SpBackendDefaults, SilentFailure>? regtestDefaults;
  int fetchRegtestDefaultsCalls = 0;

  @override
  Future<Result<void, SilentFailure>> blindbitTip(String url) async =>
      const Ok(null);

  @override
  Future<Result<void, SilentFailure>> testBackend(
    SpBackendKind kind,
    String url,
  ) async => const Ok(null);

  @override
  Future<Result<SpBackendDefaults, SilentFailure>>
  fetchRegtestDefaults() async {
    fetchRegtestDefaultsCalls++;
    return regtestDefaults ??
        const Err(SilentUnexpected('fetchRegtestDefaults not used in tests'));
  }
}

SilentPaymentKeychain spKeychain(FakeSecureStoragePlatform platform) {
  platform.install();
  return Secrets(
    authority: unlockedSessionAuthority(),
    scratchDirectory: () async => '/tmp',
  ).silentPaymentKeychain;
}

/// In-memory fake of [SpAutoScanRepository]; the choice is not persisted in
/// tests.
class FakeSpAutoScanRepository implements SpAutoScanRepository {
  bool? stored;
  bool _isEnabled = true;

  @override
  bool get isEnabledNow => _isEnabled;

  @override
  Future<Result<void, SilentFailure>> warmUp() async {
    _isEnabled = stored ?? true;
    return const Ok(null);
  }

  @override
  Future<Result<void, SilentFailure>> save({required bool isEnabled}) async {
    _isEnabled = isEnabled;
    stored = isEnabled;
    return const Ok(null);
  }
}

class FakeSpFeatureGateUsecase implements GetSpFeatureGateUsecase {
  bool allowed;

  @override
  int viewGeneration = 0;

  /// Runs inside the gate read, to change the view while a command waits.
  void Function()? onCheck;

  FakeSpFeatureGateUsecase({this.allowed = true});
  @override
  Future<bool> execute({
    BitcoinNetwork? network,
    SpBackendConfig? config,
    bool allowUnconfigured = false,
  }) async {
    onCheck?.call();
    return allowed;
  }

  @override
  Future<Result<bool, SilentFailure>> check({
    BitcoinNetwork? network,
    SpBackendConfig? config,
    bool allowUnconfigured = false,
  }) async {
    onCheck?.call();
    return Ok(allowed);
  }
}

/// Answers [SpBackendConfigRepository.fetchStored] from the mocked `fetch()`,
/// with every stored config owned by [testSpOwner].
void stubStoredFromFetch(SpBackendConfigRepository mock) {
  when(() => mock.setUpGeneration).thenReturn(0);
  when(mock.fetchStored).thenAnswer(
    (_) async => switch (await mock.fetch()) {
      Ok(:final value) => Ok(
        value == null
            ? null
            : (config: value, owner: testSpOwner, revoked: false),
      ),
      Err(:final failure) => Err(failure),
    },
  );
}
