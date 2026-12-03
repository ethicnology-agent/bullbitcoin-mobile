# notifications

Local notifications for the app: a durable store of observed events and of the aggregates waiting to be shown, and their delivery through `flutter_local_notifications`.

## Store

`notifications.sqlite` is created by a single `CREATE` with `user_version` 1; it is unpublished and has no migration.

- `topics`: a topic is initialized by its first complete foreground observation, even when it holds no event. That history is a silent baseline.
- `observed_events (topic_id, event_id)`: inserted with `INSERT OR IGNORE` in bounded batches.
- `outbox`: pending or claimed aggregates only, deleted once delivered.
- `platform_ids`: a counter allocated with each aggregate in the same transaction. An ID is never reused, so a notification still on screen is never replaced; exhaustion is refused.

Other durable notifications may reserve a positive platform ID from the same counter without creating an outbox entry. An interrupted reservation may leave a gap; IDs are never recycled.

An `Observation` carries one topic and event identities, never text. The package knows nothing of wallets: `packages/background_tasks/lib/src/wallet_payment_observer.dart` maps payments to topics and events. The two transactions that matter are in `SqliteNotificationStoreRepository`:

- `recordForeground` stores what a foreground sync saw and initializes its topic. Those events are never announced.
- `recordBackground` ignores a topic the foreground never observed. Otherwise the events it stored for the first time become one pending aggregate, built by the caller, in the same transaction.

Rule P2 is the selected policy: a pending aggregate stays until it is delivered, even if the app shows its payments in the meantime. A sync is not a consultation. Deleting pending aggregates during a foreground observation could also remove an aggregate created in the background after that observation's snapshot.

`openForegroundNotificationStore` creates the store. `openExistingNotificationStore` never creates or migrates it, and refuses a missing, older or newer store.

## Delivery

`NotificationsFacade.deliverPending` claims one aggregate at a time by token and deletes it once shown. A crash after the show replays it under the same platform ID; a claim taken over after its lease cannot be settled by its first owner. The permission decides first:

- allowed: show;
- refused: settle without showing, so granting it later replays no backlog (`NotificationsPermissionDeniedFailure`);
- undetermined: keep everything pending (`NotificationsPermissionUndeterminedFailure`).

A tap opens the app: notifications carry no destination. `initialize` never asks for the permission; `notificationPermissions` serves settings and the startup wizard without a store.

## View policy

The host provides a `NotificationPolicyPort` (published by `package:notifications/setup.dart`), asked per `NotificationOwner`: a wallet ID or, for Ark, a seed fingerprint. While the app is locked on an installation where Mirage is active nothing surfaces; once unlocked, only what the active view owns. Only an explicit yes surfaces; an unreadable policy refuses.

- `recordBackground` asks the policy: a refusal stores the events silently, without an aggregate, so they never surface later. Each aggregate stores its owner (`outbox.owner`).
- `deliverPending` claims, decides, shows and settles each aggregate within the store's exclusive section. A refused aggregate is settled unshown.
- `surface` and `exclusively` give other notifications (Ark exit notices and expiry reminders) the same section.
- Every show reads the policy again once shown and removes what it just showed when the policy now refuses: a worker owns its late shows, even when a withdrawal gave up waiting for its section. A removal that fails keeps the aggregate as `cancel_owed` in the outbox (never shown again); the next delivery retries the removal and a withdrawal clears it with everything else.
- `withdrawAll` (also `PaymentNotificationStore.withdrawAll`) deletes pending aggregates and cancels every shown or scheduled notification of the app, within the same section. The integrator calls it on Mirage activation, on every lock and on every view switch, once the new state is visible to the policy. Once it returns, nothing authorized under the old state is displayed, in any isolate.

The exclusive section is a `BEGIN IMMEDIATE` transaction on the store file, shared by every isolate, plus one queue per file in each isolate so that connections of the same isolate wait asynchronously; a section's wait covers that queue too, so a withdrawal behind an in-flight show of its own isolate stays bounded. The connection's `busy_timeout` is 0 once the store is open, so SQLite never blocks an isolate (the UI isolate included): a writer waits for another isolate's section by retrying with asynchronous delays, for up to five seconds (`SqliteNotificationStoreRepository.busyWait`).

`withdrawAll` waits up to 30 seconds (`NotificationsFacade.withdrawalWait`). If it still cannot enter, it returns the failure and the withdrawal stays owed (`withdrawalOwed`): the next delivery, show or withdrawal through that facade withdraws first, and the integrator retries on the next transition. It never gives up silently.

`PaymentNotificationStore.withdrawAll` first removes what is on screen or scheduled through the platform alone, before anything that can fail, even when the outbox location or the store is unavailable. It then waits, up to 30 seconds, to enter the outbox's section: a worker holding it finishes a show it already authorized, and the withdrawal inside the section removes it again; while waiting, it removes what is on screen every 250 ms. It reports Ok only once the section withdrawal succeeded. Otherwise the store part stays owed in the isolate (`PaymentNotificationStore.withdrawalOwed`), whatever instance failed it, and the next opening of that outbox withdraws before any other use.
