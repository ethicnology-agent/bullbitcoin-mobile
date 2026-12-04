# views

Mirage: the views of one installation. The member lists the views a session opened, selects wallets of the view in use per seed (a watch-only wallet is its own unit, a different BIP39 passphrase is a different seed) to create a view, protects it (one PIN for every view, the PIN of the view in use, or a different one), checks the backups a PIN needs, and shows the detail of a view: use it, give it a different PIN, rename it, its background sync, its wallets and its deletion. It also builds the switcher of the view in use, which draws nothing while the session opened a single view.

Mirage management is available in developer mode. Secrets owns access and the views opened by the session.

The host may lend two things through `ViewsFeature.mount`: `onBackUp`, the existing backup test flow, and `walletTrailing`, the balance of a wallet row, so this member depends on neither backups nor balances. Without `onBackUp` the backup check lists the seeds and offers no test.

Layers: `ui → presentation (cubits) → domain/usecases → ViewsPort ← data/SecretsViewsPort`.

## PINs

A new or changed PIN has 6 to 8 digits (`PinLength`); a PIN stored by an earlier release keeps opening the app. Every proposed PIN (a new view with a PIN, "Use a different PIN") is counted by the inventory like an unlock, and its cooldown applies: after the third failure, 60 seconds more per failure, up to one hour. The screens show the wait, never an attempt count.

Every refusal of a proposed PIN reads the same: "This PIN can't be set." Whether the PIN is too weak, already protects another view, or the installation holds no room for another credential is never told, so a refusal reveals no hidden view. A PIN another view already uses joins that view's credential silently and opens nothing until an unlock with it.

No screen removes a PIN, for anyone. Removing one would have to remove it from every view at once, which would tell a decoy holder that other views exist, or leave views unprotected while others stay protected, which would reveal them. A PIN can only be changed; dropping protection means reinstalling and restoring from the backups.

The PINs are secrets here too. They live in the private state of the PIN steps that ask them and reach the command as its argument; no cubit state, log or getter holds them, and the PIN pad is drawn only once screen capture is blocked. Capture blocking follows the user's Screen Privacy preference, like every protected screen of the app: with the preference off the pad shows and capture is allowed, as the user asked. The access PIN screens (unlock, PIN setting) never block capture at all, so these screens are never weaker than them; forcing the flag against the preference would be a separate, app-wide decision.

## Inventory integration

The adapter captures the live foreground grant for each write. The inventory validates wallet membership, checks backups again inside the transaction, and publishes committed view summaries. First protection and view creation commit together. A separate PIN can protect the new view in that same transaction. With protection already configured, changing a view's PIN affects only the named opened view.

Deleting an inactive view checks the backups and custody dependencies of the wallets it lists. The outcome is the same whether or not an unopened view holds the same seed. The custody coordinator completes physical deletion after the inventory records it. The real adapter and the fake both run the deletion contract in `test/support/views_port_contract.dart`.

The shell supplies the backup test flow and returns to the calling Mirage step after a successful test. The home header offers view switching when the session opened at least two views, independently of developer mode. The active view supplies wallet rows for Mirage.
