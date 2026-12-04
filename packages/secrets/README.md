# secrets

User secret material — BIP39 mnemonics and raw seeds — behind a custody boundary. `Secrets` manages creation, storage and recovery. A `Secret` is a handle for operations on one stored secret; neither object holds mnemonic words or a seed.

Custody owners implement the public `SeedReferencePort`; the application registers every owner before exposing deletion and refuses deletion if any inventory fails or is incomplete.

`ParentCustodyAdmissionPort` is the host's cross-process admission contract for publishing a parent-seed obligation and checking/deleting an unreferenced parent. Secrets supplies the contract only; the wallet owner supplies persistence and policy. Its scoped `ParentCustodyLease` reads `ready`, `deleting` or `deleted`, and commits deletion state independently of the exclusion lease. A callback must publish its durable obligation before returning; fetching a handle alone does not protect a seed. Lease methods refuse use after the callback ends, and an admission budget never truncates admitted work.

The wallet's manual deletion and orphan cleanup both hold this admission through complete reference inventory and `Secrets.trash`. Deletion also requires a tested backup: after the reference inventory and any foreground reconciliation, and before the durable `deleting` marker, the deletion asks the same `InventoryBackupVerification` the inventory opened with — a verified proof deletes, a missing proof refuses with `ParentCustodyBackupRequiredFailure`, and an unreadable one refuses with `ParentCustodyBackupUnavailableFailure`, since unknown is never absent. Keeping a seed is recoverable and deleting its only copy is not, so a refused cleanup leaves the seed and its membership in place. A parent already gone while reconciling a tombstone completes without a proof, because there is nothing left to delete. A deletion interrupted after the durable `deleting` marker remains blocked for automatic cleanup. A new explicit foreground deletion request reconciles the parent with `Secrets.fetch` and complete owner inventory under the same admission; it can complete a deletion already performed or delete a reimported, unreferenced, backed-up parent. An unreadable parent is never treated as absent. These host guarantees do not change `Secrets.trash`, which remains unconditional and knows nothing of wallets.

Explicit mnemonic import learns the parent identity, takes the same admission, re-fetches the seed inside it, derives and publishes the durable wallet catalog/native state, then calls `reconcilePresent`. This deliberate foreground action can clear `deleting` or `deleted`; a missing seed refuses publication. The admission ends before balance reads or network synchronization. Default-wallet creation and startup recovery retain their existing paths; admission protects cooperating publishers rather than claiming to serialize every legacy creator.

`ParentCustodyMetadataFailure` means expected durable state is missing, malformed or incompatible. Import and manual seed deletion refuse with a localized security-metadata message; neither reconstructs `ready` automatically. An explicit foreground repair using a fresh seed read and complete owner inventory remains a follow-up. Other keystore/admission failures remain typed refusals. Tests use injected cutpoints for Dart deletion crash windows; the Python3 child terminated by SIGKILL proves SQLite cross-process exclusion and committed tombstone persistence, not termination of the Dart deletion usecase. Isolate-termination coverage is separately identified.

## Public API

<!-- secrets-api:start -->

Generated from `lib/secrets.dart`; update with `make secrets-api-docs`.

Each asynchronous `Future<Result<T, SecretFailure>>` is shown as `T`. Other returns are unchanged. `name:` denotes a required named argument; brackets denote optional arguments and show explicit defaults. Constructors, static members other than the entry points marked `static`, Object methods and internal members are omitted. Synchronous capability groups are expanded; data and widget values remain leaves.

```text
Secrets
|-- silentPaymentKeychain
|   |-- readBackend() -> String?
|   |-- writeBackend(value) -> void
|   |-- deleteBackend() -> void
|   |-- readAutoScan() -> String?
|   `-- writeAutoScan(value) -> void
|-- swapKeychain
|   |-- read(key) -> String?
|   |-- write(key, value) -> void
|   `-- delete(key) -> void
|-- foregroundSession
|   |-- capture() -> SessionToken?
|   |-- isCurrent(token) -> bool
|   `-- changes -> Stream<SessionToken?>
|-- generate([wordCount: MnemonicLength.words12]) -> Secret
|-- import(words:, language:, [passphrase:], [acceptOnly:]) -> Secret
|-- fetch(id) -> Secret
|-- list() -> List<SecretEntry>
|-- trash(id) -> void
|-- exists(id) -> bool
|-- contains(words:, language:, [passphrase:]) -> bool
|-- find(words:, language:, [passphrase:]) -> Secret?
|-- preview
|   |-- arkFingerprint(words:) -> Fingerprint
|   |-- bitcoinDescriptors(words:, language:, [passphrase:], network:, scriptTypes:) -> Map<ScriptType, ({String external, String internal})>
|   `-- matchesBitcoinDescriptors(words:, language:, [passphrase:], network:, scriptType:, expected:) -> bool
|-- static matchesFingerprint(words:, language:, [passphrase:], expected:) -> bool
|-- recoverbull
|   |-- restore(vault:, key:, [passphrase:], [allowUnverified: false]) -> RestoredVault
|   `-- fingerprint(vault:, key:, [passphrase:]) -> Fingerprint
|-- databaseKeys(module:)
|   |-- open(name:, file:, [existingSchemaVersion:]) -> Future<Result<QueryExecutor, DatabaseOpenFailure>>
|   |-- getOrCreate(name:) -> DatabaseKey
|   |-- get(name:) -> DatabaseKey
|   `-- reset(name:) -> void
`-- static databaseOpener(module:, name:, file:, schema:, deferred:, unavailable:) -> Future<Result<QueryExecutor, F>> Function() Function(bool)
```

```text
Secret
|-- info -> SecretInfo
|-- id -> Fingerprint
|-- session -> SessionToken
|-- derive
|   |-- descriptors
|   |   |-- bitcoin(network:, scriptType:, [accountIndex: 0]) -> Descriptors
|   |   `-- liquid(network:) -> String
|   |-- bip85
|   |   |-- hex(numBytes:, index:) -> String
|   |   `-- mnemonic(wordCount:, index:, language:) -> List<String>
|   |-- xpub(network:, scriptType:, [accountIndex: 0]) -> String
|   `-- swapKey(network:) -> SwapMasterKey
|-- sign
|   |-- psbt(psbt, network:, scriptType:, [accountIndex: 0]) -> String
|   `-- pset(pset, network:) -> String
|-- verify
|   |-- passphrase(candidate) -> bool
|   |-- mnemonic(words) -> bool
|   `-- seed(hex) -> bool
|-- silentPayments
|   |-- publicAddress(network:) -> String
|   `-- account(name:, network:, blindbitUrl:, electrumUrl:, dataDir:, dustLimit:, fetchConcurrencyFactor:, matchConcurrencyFactor:, [headerCheckpoint:]) -> SpAccount
`-- widgets
    |-- mnemonicView([key:], failureBuilder:, [style:], [passphraseLabel:], [passphraseLabelStyle:], [showPassphrase: false], [placeholder: const SizedBox.shrink()], [wordBuilder:], [layoutBuilder:]) -> MnemonicView
    `-- mnemonicChallenge([key:], tileBuilder:, layoutBuilder:, onSolved:, onMistake:, failureBuilder:, [onProgress:], [style:], [placeholder: const SizedBox.shrink()]) -> MnemonicChallenge
```

<!-- secrets-api:end -->

These trees describe the implemented API, not a future specification. The generator follows the exports of `lib/secrets.dart`, including exported extensions and extension types, so a renamed operation or changed default appears without a second method list to maintain. `make secrets-api-docs-check` detects stale trees in `make checks` and CI. Behavioral documentation below remains maintained by the author of the change.

## Getting started

This minimal Flutter entry point creates a secret and derives its testnet account xpub. It uses the real platform keystore and requires the package's native dependencies to be built. Supply an app-owned temporary directory for Liquid signing in the app composition root; the example uses the platform temporary directory. Displaying secret words additionally requires the host's authentication and screen-capture protection.

<!-- secrets-example:start -->
```dart
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart' show SessionAuthority;

Future<Result<String, SecretFailure>> createAccount(Secrets secrets) async {
  switch (await secrets.generate(wordCount: MnemonicLength.words12)) {
    case Ok(:final value):
      return value.derive.xpub(
        network: BitcoinNetwork.testnet,
        scriptType: ScriptType.bip84,
      );
    case Err(:final failure):
      return Err(failure);
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // The composition shares one authority with the inventory, which grants it
  // after authentication; while it is locked every operation is refused.
  final authority = SessionAuthority();
  final secrets = Secrets(
    scratchDirectory: () async => Directory.systemTemp.path,
    authority: authority,
  );
  final result = await createAccount(secrets);
  runApp(Directionality(
    textDirection: TextDirection.ltr,
    child: Text(switch (result) {
      Ok() => 'Account created',
      Err() => 'Could not create the account',
    }),
  ));
}
```
<!-- secrets-example:end -->

Keep `secret.id`, a `primitives.Fingerprint`, to fetch a new handle later. Import callers supply words once and must release their own copies afterwards; the package does not return those words. `Secret.info` is a metadata snapshot, not a guarantee that a later operation can still read the keystore. Operations re-read their material when needed.

## Lifecycle and listing

`generate` and `import` return a `Secret`. Importing an existing secret returns a dedicated duplicate failure; it never overwrites the existing entry. `contains(words:, language:, passphrase:)` and `exists(id)` are preliminary checks, not proof that a later import or read will succeed. `preview.bitcoinDescriptors(words:, language:, passphrase:, network:, scriptTypes:)` derives the public account-0 descriptors of words that are not stored, one pair per requested script type from a single seed derivation, for a chain scan before import: it reads and writes nothing, keeps nothing, and only descriptor strings leave the isolate that derives and wipes the seed. The words are read in the `language` the caller states, so every mnemonic previews its own seed and the descriptors match those an import of the same words in the same language derives. `trash(id)` deletes the secret; checking whether a wallet still needs it belongs to the application.

`preview.arkFingerprint(words:)` returns the public Bark m/350h consistency identity of an already scoped English child, with the empty passphrase required by existing Ark accounts. It never reads or writes the keystore and returns only a validated `Fingerprint`. The host must pair it with the same child supplied to Bark; the four-byte identity is not cryptographic authentication. Temporary seed bytes are wiped, but library-internal copies cannot be guaranteed erased.

`list()` returns `List<SecretEntry>`. The sealed family contains usable `Secret` handles and `UnreadableSecret` entries carrying their failure and, when recoverable, their fingerprint. A failure to read the store as a whole remains an `Err`; it must not be interpreted as an empty store or a lost seed. On Android, the platform's `readAll` may fail because of an entry in any namespace. Fetching an individual secret avoids that global read.

## Outputs and custody

| Operation | Output | Sensitivity |
|---|---|---|
| `preview.arkFingerprint` (on `Secrets`) | public Bark child fingerprint | 32-bit consistency discriminator, no spending authority |
| `derive.xpub` | account xpub | reveals addresses |
| `preview.bitcoinDescriptors` (on `Secrets`) | receive/change public descriptors of unstored words | reveals addresses |
| `derive.descriptors.bitcoin` | receive/change public descriptors | reveals addresses |
| `derive.descriptors.liquid` | confidential descriptor with its SLIP-77 blinding key | reveals amounts and assets, without spend authority |
| `sign.psbt`, `sign.pset` | signed serialized transaction data | authority for the signed transaction |
| `verify.mnemonic`, `verify.seed` | match or mismatch | no stored material returned |
| `info`, `id` | fingerprint and shape | no key material |
| `derive.bip85.hex`, `derive.bip85.mnemonic` | child entropy or words | spending authority over what the child controls |
| `derive.swapKey` | `SwapMasterKey`, an independent swap credential | spending authority over swaps |
| `inventory.createRecoverbullBackup` | encrypted vault and its separate key | together recover the words; store them apart |
| `silentPayments.account` | a live bwk Silent Payments account that scans and signs | ⚠️ bwk receives the BIP39 seed; its native account retains signing capability until disposed and released |
| `databaseKeys(module:).getOrCreate` | module database key | opens the encrypted database |
| `widgets.mnemonicView`, `widgets.mnemonicChallenge` | sealed widgets and events | words rendered on the protected screen |

The stored words, passphrase, seed and master xprv have no public getter. The grouped interface is the only public spelling. Flat implementation methods and widget constructors are internal; applications cannot call them without an analyzer diagnostic. The three derivation operations returning key material are BIP85 hex, BIP85 mnemonic and the swap master key. `silentPayments.account` returns no material to the app, but its returned account retains keys after the call: bwk-dart opens it from the full BIP39 seed. The temporary Dart copy is wiped after the call; erasure of all bridge and native copies cannot be guaranteed. The Liquid and Boltz adapters also use the full BIP39 seed. Backup keys and database keys are listed separately above.

## Derivation, signing and verification

Account xpub derivation accepts the shared `Network`, either `BitcoinNetwork` or `LiquidNetwork`. Descriptors and signatures remain chain-specific. `accountIndex` defaults to zero and selects the same Bitcoin account for xpub derivation, descriptors and signing. Mnemonic generation and BIP85 mnemonic derivation both use `MnemonicLength` through `wordCount`. BIP85 is independent of the network; the application allocates child indices.

Account xpub derivation, Bitcoin signing, Liquid descriptors and signatures, BIP85 and swap credentials honor the stored passphrase. Legacy passphrase-less Liquid defaults keep the seed lwk's word-based signer derived. A Liquid-network xpub does not necessarily describe the keys in the Liquid descriptor, for example with a different script type. Stored mnemonics support all ten BIP39 languages. Import and word verification normalize words with NFKD; seed derivation normalizes the sentence and passphrase with NFKD. Bitcoin signing constructs its BDK key from the master xprv derived in Dart from that seed. BIP85 takes the child language independently of the parent; the caller states it, and the app's application paths use English children. Silent Payments derives from the full BIP39 seed and honours the stored language and passphrase. The application still selects the default Bitcoin wallet. Default-wallet recovery must retain a passphrase independently from the vault.

Signing takes and returns base64 PSBT/PSET strings. Both chains refuse inputs asking for anything other than `SIGHASH_ALL`. A successful Bitcoin signing call may return a partially signed PSBT, as required by payjoin; success does not imply finalization or readiness to broadcast. The caller supplies required key-origin information and decides whether outputs, fees and inputs are acceptable.

`verify.mnemonic(words)` compares words only. `verify.seed(hex)` compares seed bytes, including the stored passphrase in the derivation for a mnemonic secret. A seed-only secret supports seed verification; mnemonic verification returns `MnemonicRequiredFailure`. A match is `Ok(true)`; a different seed or malformed candidate hex is `Ok(false)`; inability to read or check stored material is an `Err`.

Historical seed-only entries support xpub, Bitcoin descriptor and BIP85 derivation. Operations requiring mnemonic words — the current signers, Liquid descriptors, swap credentials, vault backup and word widgets — return `MnemonicRequiredFailure` for those entries. This is an adapter capability, not a claim that raw seeds cannot sign cryptographically.

## Language persistence and native capabilities

`import(words:, language:, passphrase:)` and `contains` require the BIP39 language of the words; no word-reading API defaults to English. `SecretInfo.language` exposes it as metadata; it is null for a historical raw seed. Storage adds the optional `language` key only for non-English mnemonics. Existing and newly imported English entries retain the original JSON shape and bytes. Unknown stored languages are unreadable entries, never an English fallback. Duplicate detection compares the complete seeds when words, languages or passphrases differ, including equivalent Unicode spellings and shared Chinese words. ⚠️ Words are stored NFKD-decomposed, so Japanese and Korean entries differ from their composed spelling: consumers normalise to NFKD before comparing.

Liquid descriptors and signatures, and the swap key, derive from the BIP39 seed of the words in their own language, so every language gets its own wallets; an English mnemonic gets exactly the keys its words gave before. Silent Payments also derives from that full seed, preserving the account of an English mnemonic without a passphrase.

Import, onboarding and default-wallet recovery offer all ten BIP39 wordlists. The in-app keyboard and suggestions normalize Unicode without exposing words to the platform IME. Detection never silently selects a language; ambiguous sentences require an explicit choice. Generation continues to use the existing English BDK generator.

Sealed display and challenge widgets obtain language in the same read as the words and support all ten lists. Their cells use the dimensions of the entire public wordlist in that language, normalized to NFKD, never those of the actual secret words. Japanese sentence layout uses the ideographic separator. No raw-word getter or semantics exposure is added.

## Recovery and module keys

`inventory.createRecoverbullBackup(secret:, metadata:)` reserves a random path for a live view member before returning `({EncryptedVault vault, VaultKey key})`. `EncryptedVault.json` is the encoded document, not a filesystem path. It contains no key. `secrets.recoverbull.restore(vault:, key:, passphrase:)` decrypts and imports the words internally, returning `RestoredVault`: a `Secret` and the caller's metadata. Restoring a vault whose secret already exists returns the existing handle, described with that entry's own language even when the vault's differs; direct `import` remains strict about duplicates. Every new RecoverBull vault stores its language in the reserved `mnemonicLanguage` plaintext field spelled as bip39's `Language.label`, including `english`. Historical keyless vaults restore as English unchanged. Open, restore and fingerprint inspection honor it; unknown values return `InvalidVaultFailure`. Caller metadata cannot override `mnemonic` or `mnemonicLanguage` and is snapshotted before the keystore read; a historical caller `language` key stays free and is returned untouched. The vault contains no passphrase; supply one separately when restoring a passphrase-protected Bitcoin wallet. The passphrase is supplied separately and verified against the vault key before import.

`inventory.createRecoverbullPasskeyBackup(secret:, backupId:, rpId:, credentialId:, metadata:)` commits the same path reservation, then seals the same words, language and caller metadata into a version 2 RecoverBull file bound to those bytes, and returns the same `({EncryptedVault vault, VaultKey key})`. The passkey protects only the server copy of that key; the file keeps the ordinary BIP85 key, including its passphrase, so open, restore and fingerprint verification are unchanged and a passphrase-protected wallet still reports `VaultIdentityMismatchFailure` until the passphrase is supplied. The RecoverBull format library owns the id, relying-party and credential validation; no passkey material enters this package.

`secrets.recoverbull.fingerprint(vault:, key:, passphrase:)` checks the candidate against the derived vault key and returns its fingerprint without accessing the keystore. It never trusts a fingerprint in metadata and never imports a temporary secret. Explicitly allowing an unverified empty-passphrase sibling does not certify the backup. The vault encryption key is derived from the original secret, including its passphrase, even though the encrypted payload contains words and their language without the passphrase.

`secrets.databaseKeys(module:)` scopes `getOrCreate(name:)`, `get(name:)` and `reset(name:)` to one module. Inject that handle instead of all of `Secrets`. Creation is serialized within the isolate and occurs only on a clean miss; corrupt entries are never replaced automatically. `get` never creates, and `reset` deletes without regeneration. The module owner must also discard the database encrypted by a reset key.

For Drift workers, capture `Secrets.databaseOpener` on the root isolate. It binds the database name, module, file and expected schema without transferring keys or a live connection. The worker initializes the keystore bridge and returns only a keyed executor or a caller-supplied failure. The owner still controls admission and verifies its readiness receipt before exposing the database.

## Sealed widgets and failures

The host styles the sealed word widgets with `wordBuilder` or `tileBuilder` and arranges them with `layoutBuilder`. `failureBuilder(context, failure, retry)` renders an error and can offer a new read after the keystore unlocks. The challenge reports `onSolved`, `onMistake` and `onProgress`; completing the selection is distinct from successful verification. A keystore failure is never reported as a wrong answer. The host supplies localized messages and owns authentication and capture protection around the screen.

Every asynchronous operation returns `Result<T, SecretFailure>`. Handle failure values at the caller's boundary; do not display diagnostic strings directly. A locked keystore is distinct from a missing secret. Programmer misuse such as a malformed database-key segment remains an `ArgumentError`. Strict value constructors validate their input separately from the asynchronous operation.

`Secrets` and `Secret` cannot be mocked by implementing their classes. Tests install the in-memory keystore from `package:secrets/testing.dart` below the real API. Use it only from test code. The package invariant suite rejects testing imports in its own production sources; the CI import gate and local Dart `make custody-check` reject testing imports, exports and resolved test-support symbols in application and workspace production code.

## Boundary checks and remaining migration

`make custody-ci-check` checks keystore access and the internal seal in CI. Local `make custody-check` resolves production Dart symbols to reject private-key derivation and vault decryption outside this package. Node-based custody and PR governance checks run only in CI; local `make checks` requires Dart/Flutter only. Swap-scoped credentials and the public-only xpub decoding adapter have explicit named exceptions; pre-import scanning needs none, since it receives public descriptors from `secrets.preview`. BIP85 child formatting and public-key operations remain allowed. This detects forbidden library operations; it is not a complete information-flow proof.

RecoverBull creation, restoration and backup inspection use the package. Decrypted vaults and their mnemonic no longer reach app presentation state. The app still receives the documented BIP85 children, swap credential, recovery key and database keys.

## Read next

[doc/design.md](doc/design.md): contracts, passphrase behavior, storage ownership, module layout, custody checks and contributor rules.

## Legacy owner keychains

`Secrets.silentPaymentKeychain` and `swapKeychain` expose closed handles. The legacy Exchange records are read only during migration under an exclusive admission. The PIN entries have no runtime capability: the access verifier lives in the inventory, and the legacy entries are read only by the import and the retirement. All operations return `Result<…, SecretFailure>`. Silent Payments owns only its backend and auto-scan settings. Swaps accepts only the closed legacy `swap_` key formats used for canonical network-qualified blobs, master keys and the shared fingerprint counter, and rejects other namespaces before storage access. No capability lists the keychain or accepts a caller-selected prefix.

The explicit legacy PIN key allowance is `securityKey`. The remaining fixed keys are `failedUnlockAttemptsKey`, `unlockLockedUntilKey`, `exchange_api_key`, `exchange_api_key_testnet`, `sp_backend_config` and `sp_auto_scan_enabled`. The handles access these entries in place with Android `resetOnError: false` and `migrateOnAlgorithmChange: false`, and iOS `first_unlock_this_device`. Moving SP configuration to another store would require a separate migration. Exchange owns its diagnostics without duplicate keychain reporting.

## Reading a previous install's phrases

Reading the previous install's FSS9 recovery phrases is not this package's job: that capability and its Android plugin live in `features/legacy_rescue`, which composes the rescue over the generic comparison this package keeps — `Secrets.matchesFingerprint` answers, without a store or a session, whether words and a passphrase derive a given fingerprint.

## Encrypted wallet inventory

`SecretsInventory.foregroundSession` in `package:secrets/storage.dart` lets composition capture the live grant, check it synchronously and observe replacement or revocation without granting or revoking access. `listDescriptorsFor` refuses missing or stale authorization rather than reading from whichever view is now active. A token from another authority cannot authorize a read, even for the same view and generation. Background descriptors still use their separate persisted grants.

`SecretsInventory.viewScope` supplies the session-bound membership reads for wallet and seed features. A captured view exposes its token, opaque view ID and current status, and separates an absent membership from a storage failure. Lock and switch invalidate it permanently. The scope signals session transitions and Mirage activation. The admitted background descriptor store can read the sticky Mirage flag for notification policy without opening a foreground grant. Installation-wide recovery wallet lookup and wallet-holder resolution are reserved for settlement and system label writes.

The Secrets schema owns wallet definitions, BIP85 derivation records and access views. `package:secrets/migration.dart` supplies the foreground participant for split-v1. It copies the inventory from a read-only schema-16 snapshot and verifies every destination value before committing its receipt in `access_state`. A wallet marked local keeps its expected seed fingerprint even when the seed cannot be read. Descriptor spelling, nullable labels and unknown legacy enum text survive the copy. Legacy imports and earlier inventories have no receipt proving that deleted wallets were tracked from the start, so their surviving wallet rows and custody network records can only provide partial evidence.

When the source contains wallets, an existing PIN becomes a salted Argon2id verifier and the failed-attempt count and lockout are copied in the same transaction. An inventory initialized without wallets starts unprotected, including after an iOS reinstall where the keychain can survive the app container. The importer skips malformed seed keys and leaves the receipt pending when the keystore listing is unavailable. It retains the legacy file and keychain entries for coordinated retirement after all owners verify their data.

On the first foreground open of an inventory admitted by an older build, Secrets reconciles access before publishing a session. A legacy PIN takes precedence for an older imported inventory until the access receipt records the handover. A fresh receipt never imported a credential, so a PIN already registered in that inventory takes precedence. If the legacy PIN is absent, an existing inventory credential stays in force. Reconciliation preserves the greater failed-attempt count and deadline when importing legacy protection. A failed read blocks startup and leaves the receipt retryable. The receipt records the handover without deleting the legacy keys, so a legacy PIN is never imported twice.

The storage library opens an existing admitted inventory. Its foreground capability checks the session before reading or mutating wallet registrations and rechecks the session before returning data. Locking withdraws inventory access. Credential checks and attempt updates share one transaction. PIN retries honor the wait each failure earns: 60 seconds per failure beyond the third, capped at one hour. A PIN set or changed has six to eight digits (`PinLength` in `package:secrets/storage.dart`, shared with the PIN screens) and is not weak (`PinStrength`, judged only inside a proposal, see below); a shorter or weak PIN set by an earlier release still opens the inventory. The earned wait is persisted with the boot-clock reading it starts from and the boot that reading belongs to (`cooldown_ms`, `cooldown_boot_ms`, `cooldown_boot_id`), and runs on that clock, which the user cannot set: a relaunch neither restarts nor skips it, and a wall-clock change cannot shorten it. A boot is named by `/proc/sys/kernel/random/boot_id` on Android, which AOSP's SELinux policy lets every app read, and by the `kern.bootsessionuuid` sysctl on iOS. In another boot, only the time since that boot counts, so the wait owed is never more than the wait earned, whatever the uptime was before. Once the wait has elapsed, or an unlock followed it, it is recorded as owed no more, at the next unlock, proposal or opening of the inventory, and then never comes back; a wait that elapsed while the app stayed closed and the phone then restarted before the next opening can be owed again for at most its earned duration less the new uptime. Forgetting failures with time never shortens it, and a wait recorded without its duration is captured from the count before any failure is forgotten. A wait without a boot reading from a named boot (an imported state, a development row adapted without its boot, or a boot clock or boot name that could not be read) has no trusted elapsed time in a new process and runs in full from the first observation, on the process's monotonic stopwatch alone: setting the wall clock back or forward changes nothing. Once that stopwatch has timed it out, the next unlock or proposal records it as served; when the boot can be named, what is left is anchored in it at the next write. Reading the status never writes, so with an unreadable boot clock or boot name a wait served in a process that ends before any write is owed again on relaunch: a conservative residual that never shortens a wait and never grants an extra guess. A successful unlock never resets the failed-attempt count, for anyone and however many PINs exist, so the count and the cooldown it earns look the same in every installation. Failures are forgotten with time instead: one per full hour of boot-clock time, read through the `BootClock` port, whose `SystemBootClock` uses `clock_gettime` through `dart:ffi` with `CLOCK_BOOTTIME` on Android (the clock behind `SystemClock.elapsedRealtime`) and `CLOCK_MONOTONIC` on iOS, both counting deep sleep and neither settable by the user; Darwin's `CLOCK_UPTIME_RAW` does not count sleep and is not used. The reading is persisted with the count (`decay_boot_ms`); an unlock or a proposal applies and persists the decay under the write lock, keeping the leftover part of an hour, while the cooldown display computes it without writing. The decay anchor also records its boot (`decay_boot_id`): after a reboot only the time since boot counts, which never overstates real time; the wall clock is never read for decay, and an unreadable boot clock forgets nothing. Protecting an unprotected view requires a tested backup for every secret member, regardless of wallet defaults or active network; a watch-only-only view needs no seed proof. A membership owes that proof while it holds a stored secret, even with no wallet, and while any locally signing wallet still references it, even with no stored secret — the latter is a seed to recover, not a leftover. A membership with neither is what removing the last wallet leaves behind, since deleting the seed keeps the view's `secret:` entry, and it owes nothing, so it cannot block a PIN. Each member is read on its own, so an unrelated unreadable entry cannot decide it, and a keystore or inventory that cannot be read is unknown, never absent. A secret published by a registration always owes a proof, whether or not the view already lists its `secret:` membership and whether or not its words are stored: a leftover membership is not evidence of a backup, so presence cannot decide it. Only a seed a locally signing wallet of the same view holds is already protected, and a second wallet of it adds no seed; wallets of other views never decide the proof owed. That check runs before any wallet or property is published. The inventory uses the verifier bound at composition, and changing an existing PIN does not require a new proof. Before preparing wallet properties in a protected view, it checks the backup evidence that will survive replacing that wallet's usage record; it refuses to destroy an existing proof, while a legacy unbacked member can still gain another wallet. An unreadable proof fails closed. A protected watch-only view is not thereby considered backed up. The active view's background grant controls a separate descriptor-only capability for sync.

Protection is all or none. With no PIN anywhere, the first PIN protects every view in one transaction, and its backup check covers the secrets of every view: a missing or unreadable proof protects nothing. When that PIN protects two views or more, the inventory records that Mirage is active in the same transaction; the flag is never cleared. There is no PIN removal, on any installation: once a PIN exists it can only be changed, since removing it would have to open every view, including those another PIN protects. Dropping a PIN means reinstalling and restoring from backup.

Each credential keeps a salted Argon2id verifier at the OWASP Password Storage Cheat Sheet minimum (19 MiB, two passes, one lane), its parameters stored with it. An installation holds at most three distinct PINs, and every unlock and every proposal derives exactly three verifiers, concurrently, each in its own isolate: the stored credentials plus placeholders with fresh random salts, which never decide a match. The work and its duration therefore do not tell how many PINs exist. The threat considered is a person holding the phone, not a forensic attacker. A new or changed PIN that is weak (one repeated digit, consecutive digits up or down, or a numeric entry of six to eight digits in the SecLists top-1000 passwords) is never proposed successfully: a PIN already stored keeps unlocking whatever it is, a four-digit legacy PIN keeps unlocking, and a new view can still inherit the PIN of the view in use without a proposal. Once a PIN exists, a proposal waits for the cooldown, spends its attempt and derives its three verifiers before anything is judged: a weak PIN is then refused with `PinRejectedFailure`, even when it matches a stored credential, since a successful join would confirm that PIN exists; otherwise one matching a stored credential joins it, and one that would need a fourth PIN is refused with the same `PinRejectedFailure`, so the refusal never tells whether other PINs exist. At the limit, a change that leaves one credential without a view rewrites it in place with the verifier already derived against its salt. The first PIN, with no other to hide, refuses a weak PIN before writing anything. Schema v1 is unpublished, so no verifier with earlier parameters exists in a release; a development verifier with earlier parameters is unsupported and refuses access rather than opening anything.

Once a PIN exists, a PIN set or changed is a proposal. It waits for the cooldown that unlocking observes, spends one attempt of the same budget whatever its outcome, and is derived against every credential, so proposing PINs never guesses faster than unlocking. A proposal that is not weak and matches an existing credential moves the views to that row instead of writing a duplicate; otherwise they get a new row, and a row no view uses is deleted. Either way it opens nothing: the views of a matched credential open only at the next unlock with that PIN. The device PIN flow changes the active view and the opened views sharing its credential. Mirage calls `ViewAdministration.setPin` to change just one opened view. Both commands leave the protection of unopened views in place. `dissociateView` is retired.

`ViewAdministration.create` writes the view, its members and its PIN in one transaction. By default the new view takes the PIN of the view in use, or none in an installation without a PIN; `ViewProtection.pin` gives it a PIN of its own, refused with `FirstPinRequiredFailure` before the first PIN and otherwise charged and joined like any proposal. A protected new view needs a tested backup of the seeds it receives, and the second protected view turns Mirage on. `ViewProtection.first` protects all existing views and creates the new view in the same transaction. The optional `own` PIN gives the new view a separate credential. The transaction rechecks the backups of every seed it protects.

A view lists a wallet only through its own `wallet_members` row, which keeps that view's label, birthday and default flag; `view_members` keeps custody only, the `secret:` memberships of seeds and BIP85 parents. Every wallet, seed-backed or watch-only, is listed this way, and holding a seed never lists a wallet of it by itself. `setWalletProperties` writes the active view's row and never another view's. `ViewAdministration.create` gives the new view the wallets the view in use lists of each seed it shares and each watch-only wallet it names, with that view's properties, and `attach` does the same for one seed without overwriting what the target already lists; a copied default flag yields to a default the target already has on that network. `detach` takes the seed's wallets out of the view in use only, and deleting a view drops the watch-only wallets no other view lists. `registerWallet` lists an already registered wallet in the active view once its whole identity matches (network, signer, fingerprints, public key and descriptors, checksums ignored), and another wallet under the same identifier is `WalletAlreadyRegisteredFailure`, never an overwrite, wherever it is listed: the outcome is the same whether or not another view lists it. A residual oracle remains: an identifier encodes the fingerprint and derivation path but not the public key, so a deliberately forged or colliding watch-only fingerprint is refused as a duplicate where an absent row would register; producing one is outside the non-technical threat model Mirage defends against. A seed the view does not hold is taken only when the session made or proved its words, and is otherwise not found, whoever else holds it. Registration and removal require a caller to pass the `SessionToken` it checked as `session`: a view switch since then is refused inside the write transaction and nothing is written; `OpenedViews.administration.attach` checks its own token the same way. `deleteWallet` checks the wallet’s default flag and ongoing dependencies before removing it from the active view. `removeWallet` compensates for failed provisioning. The last removal records a `deletion_intents` row for the native store and keeps the shared wallet row until the coordinator confirms native deletion; a view with no other local wallet and no BIP85 child of the seed also lets the seed's membership go once its tested backup is verified, and a seed nothing holds any more is recorded too. `releaseSeed`, `OpenedViews.administration.detach` and view deletion work the same way: their refusals come only from what the view can see (a wallet of it still using the seed, `SecretInUseFailure`; a missing or unreadable tested backup), never from whether another view holds the seed. Detach and view deletion also refuse to remove a default wallet or a wallet with active Payjoin or a pending swap or order whose named wallet sides are all listed in the view.

`backupCandidates` returns two verdicts per wallet of the calling view: `exclusive`, the installation-wide safety decision (no other view lists it or holds its seed and no other wallet anywhere carries one of its descriptor public keys), and `ambiguousHere`, what the view may be told (a key carried by another wallet of this view, or keys it cannot read). The metadata backup never backs up a wallet that is not exclusive, but shows the reason only when it is ambiguous here; a group excluded only because of another view reads as any included group, a known limit of metadata backup.

Physical deletion belongs to the custody coordinator in `package:secrets/custody.dart`. `CustodyLock` serializes every custody command of the foreground process — import and registration, removal, seed release, view administration and deletion — with one documented lock order: the custody lock, then one seed's parent custody admission, then one store's native writer lock, then a Secrets write transaction, never held across the others. `SeedReferences.completeDeletions` carries out each recorded deletion only once no view's membership, no local wallet row, no other `SeedReferencePort` owner and no `CustodyDependencies` answer holds it, reading them again under the parent custody admission for a seed and, through `NativeStoreRelease.release`'s `stillReleased`, under the writer lock for a native store; `ReleasedWalletCleanup` participants (the signer-device association) follow a confirmed store deletion. A registration that lists the wallet or seed again cancels its recorded deletions in its own transaction. The app supplies installation-wide custody checks for ongoing swaps and orders, recoverable Payjoin sessions, Ark references and funding operations, Silent Payments ownership and pending Exchange orders. Before removing a local wallet row, Secrets records its network under the seed fingerprint in `seed_custody_networks`, in the same transaction. The seed check unions those records with the networks of all remaining local wallets, across views. Physical seed deletion clears its records. Fresh inventories record that this history has been tracked since initialization. Exchange checks only the matching backend for a wallet or for each network in a complete, nonempty seed history. Signet and regtest have no Exchange backend. For an empty or incomplete seed history, Exchange checks both backends. A failed network read yields an unknown hold. An unavailable answer keeps the deletion intent queued. The default `UnwiredCustodyDependencies` keeps custody when no integration was supplied. A seed deletion resumes exactly its own interrupted steps (`deleting`, or words already trashed, or `deleted` with the intent still recorded); absence counts as done only when the keystore proves it. The app retries the recorded deletions on every unlock.

The host gives features the read-only `WalletInventory` from `package:secrets/secrets.dart`, implemented by the admitted `SecretsInventory`. A targeted lookup distinguishes a wallet not visible to this view, unreadable metadata and a storage read failure. The concrete chain and network come from storage, not from the derivation path or the app's current environment. Network selection returns readable wallets in wallet ID order and their explicit defaults; it neither chooses a fallback nor resolves competing defaults. These reads never expose descriptors. The descriptor catalog for native Sync remains a separate projection, not a metadata lookup for features.

Reserve BIP85 indices per parent and application before deriving the child. Backup money and metadata reservations draw random indices and retry collisions under the inventory writer transaction; HEX and BIP39 allocations remain sequential. Keep every reservation, including revoked entries, so a retry cannot return the same child. Historical paths retain their original spelling.


### Recorded BIP85 derivations

The live inventory authorizes metadata backup sealing and opening for seeds held by its view. Secrets derives the encryption key internally from the effective seed, including any BIP39 passphrase. Discovery reads each candidate seed at most once per batch and returns the authenticating parent with each opened file. See the [metadata file format](../../features/backup_metadata/FORMAT.md).

The authorized inventory opens a `Bip85Derivations` capability via `inventory.bip85(secrets)`. Its `list()` returns metadata for all recorded children in the active view, including revoked entries. Deriving a new child reserves a distinct index in the encrypted inventory before deriving it. `reveal(parent)` checks stored paths and returns only the derived children of that parent. The BIP85 root stays in Secrets and an inventory lock invalidates in-flight results.

`changes` is the registry's data-free commit signal: it emits after a reservation, a merge, a rename or a status change commits, never for a rolled-back transaction, and never for the metadata backup's own `backup_data` reservation — that run archives the very registry it would otherwise invalidate. An event names no path, parent or grant, so an observer re-reads `list()`.
