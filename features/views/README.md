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

## Pending wiring

The screens use `ViewsPort` (`lib/src/domain/views_port.dart`). `SecretsViewsPort` implements it over the inventory published today; an operation the inventory does not publish yet answers `ViewsUnsupportedFailure` and writes nothing.

| Operation | Today |
|---|---|
| `views`, `active`, `changes` | `SecretsInventory.openedViews`, `activeView`, `lockedChanges`, plus the port's own successful commands. Changes of the wallet catalogue are not observed yet. |
| `wallets()` | `SecretsInventory.listWallets()` of the view in use. |
| `unbacked(secrets:, everyView: false)` | `SecretsInventory.unbackedSecrets()` of the view in use, kept to `secrets`. |
| `unbacked(everyView: true)` | Needs a read over every view the first PIN protects; today it answers for the view in use only, and the command checks again when it writes. |
| `create(protection: inherit)` | `ViewAdministration.create` with `ViewProtection.inherit()`. |
| `create(protection: own)` | `ViewAdministration.create` with `ViewProtection.pin`. |
| `create(protection: everyView / split)` | Unsupported: the first PIN on every view and the creation must commit in one transaction, with the backup check of every seed it protects. |
| `setPin(id, pin)` | Unsupported: `SecretsInventory.setCredential` changes the PIN of the view in use together with the views sharing it, never of one opened view alone. |
| `activate`, `rename` | `OpenedViews.activate` and `ViewAdministration.rename`, taken from the live session at each command. |
| `delete` | `ViewAdministration.delete`. The contract (`test/support/views_port_contract.dart`) requires the same visible outcome whether or not a view the session did not open holds the deleted view's seeds. Today the inventory refuses deleting a view that alone shows a seed only when no hidden view holds it; this relies on slice 2 making deletion uniform, with physical deletion deferred, and `SecretsViewsPort` joins the contract suite then. The screens add no workaround. |
| `setBackground` | `SecretsInventory.setBackgroundEnabled`. |

Inventory failures map in `viewsFailureOf`: every refused PIN proposal to `ViewsPinRefusedFailure`, a cooldown to `ViewsPinCooldownFailure`, a missing backup to `ViewsBackupRequiredFailure`, and any storage fault to the generic `ViewsUnexpectedFailure`, which stays visible: a failed read is never shown as an empty list.

Not in this member yet: the Settings entry and its developer-mode route check, the switcher in the home header, the return from the backup test, and the wallets of a view other than the one in use (the inventory does not publish them), so the deletion warning cannot list the wallets it removes yet. It says the same thing whatever other views hold: wallets of the view that no other view holds are removed from this phone.
