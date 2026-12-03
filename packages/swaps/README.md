# Boltz swaps

The Boltz owner uses one encrypted `databases/swaps.sqlite` for mainnet, testnet and regtest. Swap rows, secure-storage blobs and automatic-swap settings are scoped by the canonical network `persistenceCode`; a provider id is never a sufficient row or blob identity. Automatic-swap settings are owned by the open wallet view as well as the network. A view without a row reads exactly what a fresh installation seeds (mainnet and testnet enabled behind the first-use warning, regtest disabled), so a new view looks like a fresh install; no row ever inherits another network's or view's consent, recipient or blocking state. This does not move the engine's existing scoped swap-key handles out of Secrets.

Published standalone rows retain their current status and pending signed lockup state. The app's historical swap identities are checked before admitting the encrypted store; an ambiguous earlier import fails closed. A published unqualified mainnet or testnet secure-storage blob is adopted only after its stored row confirms the network, then removed from its old key. Development-only regtest sources are not migration targets. Legacy files and their journals remain intact.

The unpublished Boltz and public-order schema-1 snapshots were amended in place before release. A development install that already created an intermediate version of either schema has no supported in-place upgrade: export any required backup first, then clear app data with `adb shell pm clear <applicationId>` or reinstall the app before opening this revision.

The app opens `Swaps` after the owner admits the database. Its foreground handles follow provider and environment changes without reopening storage. Composition supplies the wallet catalogue, address issuance and wallet-relative transaction history.

## Public surface and wallet views

A stored swap is visible only when the open view holds every required wallet side. External destinations have no receiving wallet to authorize. Missing links hide the row. Storage and view failures are modeled failures. The settlement engine continues to claim and refund across the installation.

| Surface | Classification | Boundary |
| --- | --- | --- |
| `store.get`, `store.byTxId`, `store.all`, `store.ongoing` | (a) View-scoped | Capture the open view before reading. Filter the stored wallets before resolving ambiguity or returning any row. Hidden matches read as absent. |
| `store.watch` | (a) View-scoped | Bind the watch to its opening view and recheck wallet membership on each change. Unknown ids and hidden updates emit no swap. |
| `resolver.recordPendingLockup`, `resolver.dropPendingLockup`, `resolver.recordLockup` | (a) View-scoped | Authorize the stored wallets under the by-id write locks. Hidden and unknown ids receive the same refusal. An accepted receipt wakes settlement. |
| `retry` | (a) View-scoped | Look up the requested swap in the open view and reauthorize the exact stored identity at the engine. The caller's wallet fields never authorize an action. |
| `refresh` | (a) View-scoped | Clear backoff and drive pending lockups, claims and refunds only for visible swaps. A view or swap read failure is returned to the caller. The installation's heartbeat continues provider reconciliation. |
| `restorableSwaps` | (a) View-scoped | Use the open view's default recovery key and omit stored identities whose wallets are hidden or unreadable. |
| `rescueSwap` | (a) View-scoped | Accept a rescue entry issued to this view opening. Check destination and counterpart wallets, recheck before storing, and preserve any stored row and its original wallets. Unissued and hidden ids receive the same refusal. |
| `readAutoSwap`, `saveAutoSwap` | (a) View-scoped | Key settings by network and view. Mask an unheld recipient on read and refuse it on save. |
| `boltz.createBitcoinToLightningSwap`, `boltz.createLiquidToLightningSwap`, `boltz.createLightningToBitcoinSwap`, `boltz.createLightningToLiquidSwap` | (a) View-scoped | Authorize the funding or receiving wallet before lookup or creation and check the captured view before provider admission. Invoice reuse is constrained to the authorized funding wallet and swap type. |
| `boltz.createBitcoinToLiquidSwap`, `boltz.createLiquidToBitcoinSwap` | (a) View-scoped | Authorize the funding wallet and any wallet destination. An external address supplies only a destination. |
| `boltz.masterKeyInfo`, `boltz.masterKeyView`, `boltz.deleteMasterKey` | (a) View-scoped | Require a held Bitcoin wallet for the key's fingerprint in the current environment. The widget renders words internally. Deletion checks the confirmed key fingerprint and view again at the write. |
| `boltz.limitsAndFees`, `boltz.checkServer` | (c) Installation-wide | Query provider terms and connectivity for the current environment. Neither operation queries stored swaps or wallets. |
| `resolveRoute`, `readRouteSettings`, `setExchangeFallbackEnabled`, `setRouteOverride` | (c) Installation-wide | Select the provider policy for future requests. These preferences contain no swap, wallet or view identifiers. |
| `readServer`, `setServer` | (c) Installation-wide | Configure the shared provider endpoint and its credentials. A host change has the funds-safety guard described below. |
| `Swaps.open`, `SwapSettlement.startSettlement`, `SwapSettlement.startup`, `SwapSettlement.close` | (b) Composition | Open against the database and view scope supplied by the owner. The extension is available through `setup.dart`. Startup logs the visible census and ensures settlement runs. |
| Watcher, engine, raw row and blob stores, provider updates, reconciler, effect controls and logger | (b) Engine-internal | Retained inside the owner. Consumer handles contain private delegates and expose only the operations above. The database type in `setup.dart` is for composition supplying the admitted database. |
| Returned swaps, fees, settings, server configuration, restore entries and failures | Value data | Their fields, projections, copies and formatting operate on the delivered data. They grant no access to stored rows or settlement. |

Consumer use cases forward these capabilities. Lockup verification works on the caller's supplied swap and transaction decoder. `Autoswap.open` uses the host's callbacks and their session checks. `SwapServiceDefaults` contains static endpoints, and `SwapsViewScope` and `SwapsView` are composition inputs. Order swaps and test fixtures have separate entry points.

Changing the Boltz host is refused while any stored swap may still need its provider. Switching would cut that swap off from its funds. The generic busy refusal can distinguish a hidden in-flight dependency and is retained for funds safety. The restore list also omits a hidden stored identity where another installation using the same recovery key could offer it for rescue. The engine still refuses to drive an id shared by two chains in one environment.

## Dependencies

Composition supplies fresh receive addresses for claim and refund destinations, and wallet-relative transaction evidence for swap reconciliation. These callbacks avoid importing either feature owner from the package.
