# Boltz swaps

The Boltz owner uses one encrypted `databases/swaps.sqlite` for mainnet, testnet and regtest. Swap rows, secure-storage blobs and automatic-swap settings are scoped by the canonical network `persistenceCode`; a provider id is never a sufficient row or blob identity. Automatic-swap settings are owned by the open wallet view as well as the network. A view without a row reads exactly what a fresh installation seeds (mainnet and testnet enabled behind the first-use warning, regtest disabled), so a new view looks like a fresh install; no row ever inherits another network's or view's consent, recipient or blocking state. This does not move the engine's existing scoped swap-key handles out of Secrets.

Published standalone rows retain their current status and pending signed lockup state. The app's historical swap identities are checked before admitting the encrypted store; an ambiguous earlier import fails closed. A published unqualified mainnet or testnet secure-storage blob is adopted only after its stored row confirms the network, then removed from its old key. Development-only regtest sources are not migration targets. Legacy files and their journals remain intact.

The unpublished Boltz and public-order schema-1 snapshots were amended in place before release. A development install that already created an intermediate version of either schema has no supported in-place upgrade: export any required backup first, then clear app data with `adb shell pm clear <applicationId>` or reinstall the app before opening this revision.

The app opens the engine with `Swaps.open` after the single database has been admitted. One set of `store`, `resolver` and `boltz` handles follows provider and environment changes without reopening storage; `followEnvironment` does not start polling by itself. The package reads and updates the Boltz server and autoswap settings, with a typed failure for unsupported environments. Before the app wallet catalogue is retired, composition supplies the wallet choice and wallet-relative address and history projections.

## Wallet views

`Swaps.store` is the view-scoped read: a swap is visible only when the open view holds every wallet it moves funds between, a hidden swap reads as one that is not stored, and an unreadable view is a failure. Retry and rescue are limited to the open view. A rescue never replaces or merges into a stored row, readable or not, whichever view holds it; the stored swap is handed to the watcher, whose existing reopen logic decides whether a settlement recorded without proof is reopened, so a claim or refund goes to its original wallets. The restore list omits a swap stored for a view that is not open, where a fresh installation with the same seed would list it as restorable: a view can notice that difference only by comparing against such an installation. The watcher reads every stored swap, so funds are claimed or refunded whichever view is open.

Changing the Boltz server is refused while any stored swap, including one hidden from the open view, may still need its provider: switching would cut that swap off from its funds. The refusal is the same "Finish your ongoing swaps before changing the swap server." an ordinary installation shows, but a view with no visible swap in progress that gets it can infer that another view holds one. This residual hint is accepted for funds safety.

## Dependencies

Composition supplies fresh receive addresses for claim and refund destinations, and wallet-relative transaction evidence for swap reconciliation. These callbacks avoid importing either feature owner from the package.
