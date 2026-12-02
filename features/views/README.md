# views

Mirage: the views of one installation. The member lists the views a session opened, selects wallets of the view in use per seed (a watch-only wallet is its own unit) to create a view, protects it (one PIN for every view, the PIN of the view in use, or a different one), checks the backups a PIN needs, and shows the detail of a view: use it, give it a different PIN, rename it, its background sync, its wallets and its deletion. It also builds the switcher of the view in use.

The member sits behind a build gate. `ViewsFeature.mount(enabled: false)` contributes no route and builds empty widgets, which is the production state: `BULL_MULTI_VIEW` is not defined for release and reproducible builds. Nothing here decides access. The inventory in `secrets` decides which views a session opened, which view is in use, what each may reach and whether a PIN is accepted; this member only asks it through the published capability and shows the answer.

The host lends three things through `ViewsFeature.mount`: the route access (superuser and developer mode, read at each navigation), `onBackUp`, the existing backup test flow, and optionally `walletTrailing`, the balance of a wallet row, so this member depends on neither backups nor balances.

PINs are secrets here too. A PIN-sensitive command (a new view with a PIN of its own, "Use a different PIN") asks the PIN of the view in use first and hands it, with the new PIN, straight to the inventory, which counts it like an unlock. The PINs live in a private field of the flow widget that asked them and reach the command through a closed, argument-free command object; no cubit state, log or getter holds them, and no screen shows an attempt count.

Layers: `ui → presentation (cubits) → domain/usecases → ViewsPort ← data/SecretsViewsPort`.

Accounts derived from a seed outside the wallet inventory (Silent Payments, Ark) come from each feature's own published read of their seeds (`Silent.accountSeeds` from `package:silent/silent.dart`, `ArkSeedAccounts.listEnabledParents`), which already answers empty or a failure when the feature is unavailable here; the shell only selects them for `ViewsFeature.mount`. This member collapses them to one row per kind and seed, ignores a feature that is not mounted or whose read fails, shows each under its seed, selected with it, and shows none while the views have a PIN, since their installation-wide stores are then off (R3). It depends on neither feature.

`onBackUp` completes when the user is back on the calling route, including after a successful test: the shell opens the test through `BackupReturn`, so success returns to the backup check instead of the wallet home.

The backup test flow (`BackupsNavigation.open`) chooses the seed it tests and cannot be pointed at a fingerprint, so the backup check lists the seeds the inventory reports and offers one "Test your backups" action, then reads the list again.

Not in this member yet: moving a seed between views, the wallets of a view other than the one in use and the names of the views sharing a PIN (the inventory does not publish them), and the entries in Settings and on the home screen. They arrive with the activation.

Run the gate-open suite with `make secrets-multiview-test`: it covers the route gate and `SecretsViewsPort` over a real inventory file.

`legacy_storage` is a dev dependency only: that port test admits the inventory file through the same native file gate (`NativeFileGate`, from `package:legacy_storage/coordination.dart`) the app uses at startup, so it can run the real `SecretsInventory` instead of a double of the custody boundary. Production code never imports it.
