# Ark feature

## Exit notifications

The Android Regtest Ark worker may notify when a fresh, complete exit observation shows every member of a journalled exit group as claimable. A separate durable ledger keeps one platform ID per account and group; it never replays a show from a stored observation. Claim admission records and attempts cancellation while the Ark writer is held, and a later observation retries an interrupted cancellation. A fresh observation that no longer shows the whole group claimable withdraws its alert without announcing the group again. A refused OS permission settles the alert without a backlog; an undetermined or unavailable gateway can retry only after another fresh observation.

The foreground creates the ledger and the headless worker opens only an existing ledger. A missing initialized ledger, a damaged marker or invalid stored state is refused rather than silently resetting deduplication. SQLite and Android effects are not atomic: a crash after claim admission can leave an alert visible until a later observation, and a crash after showing can replay the same ID without an intervening cancellation. A notification the user has dismissed can still be shown again after an interruption. These alerts do not prove that a claim has been signed, broadcast or confirmed.

Exit notices and expiry reminders also follow the host's notification policy (`package:notifications/setup.dart`): each is decided and shown, or scheduled, within the notification outbox's exclusive section, so a withdrawal on lock, Mirage activation or view switch never races them.

## Wallet views

An Ark account follows the seed it derives from (`ArkAccountId.parent`): the foreground shows it only in views holding that seed, through `ArkViewScope`. Lists, the selected account, reads, streams and commands are admitted by the session in use and discard a result once that session ends. Background renewals, claims and exits keep every account, whatever the view.

A Board confirmation asks its admitting session once, right before the signing admission. The seed is then read under the session in use, so a lock or a view switch right after the seal can still refuse it: any failure between the seal and the signature, wherever it surfaces (the revision admission closing included), undoes the seal in one transaction (`releaseUnsignedBoardSeal`), the journal is `prepared` again and the reserved coins never stay stuck. If that undo itself fails, the seal left without a signature is undone by the next confirmation of that Board or by the next reconciliation, unless a confirmation of this app is signing it right then: signed bytes are recorded before anything leaves the process, so none exist. Signed bytes are never undone.

A command already handed to Bark is not cancelled by a lock or a view switch. A payment the user started in one view may complete after the switch: the user intended it there, and its result is hidden from the new session. It surfaces again in a view holding the seed.

## Dependencies

- `sync` supplies funding, wallet display data and the native runtime used by Ark journeys.
- `address_view` renders the admitted funding address, and `spend` prepares, signs and broadcasts reserve top-ups from the account's bound wallet.
