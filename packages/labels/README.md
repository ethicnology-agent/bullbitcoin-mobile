# Labels

`package:labels/labels.dart` provides label persistence and BIP-329 import and export.

```dart
final opened = await Labels.open(file: file, admission: admission, listAttributedFreezes: listFreezes, freezeAttributedOutpoints: freeze, openWallet: openWallet, readInSession: inventory.readInSession, views: SessionLabelViews(authority));
if (opened case Err(:final failure)) return Err(failure);
final labels = (opened as Ok<Labels, LabelFailure>).value;
final all = await labels.fetch();
final matching = await labels.fetch(reference: txid);
final suggestions = await labels.suggestions(type: LabelType.address);
final saved = await labels.store(NewLabel.addr(address: address, label: note));
final removed = await labels.trash(labelId);
```

Labels belong to a view. Every operation (reads, suggestions, stores, trash by id, BIP-329 import and export, metadata-backup capture, preview and apply) captures the view in use from the `LabelViews` port of `package:labels/setup.dart` when it starts, touches only that view's labels, and fails with `LabelsSessionFailure` (a revoked backup for backup operations) when no session is open or when the session changes before it ends. Nothing read is returned and a write still open at the switch is rolled back, but writes that committed before the switch stay in their view: an import stores its labels before its freeze step, and a metadata-backup apply commits its labels before applying freezes. A switch during an import's freeze step writes no further freeze; freezes of the user's own wallets written before the switch stay while the import reports `LabelsSessionFailure` (accepted residual: freezes only protect coins and reveal nothing to the new view). There is no default view. Trashing an id that is not one of the view's labels succeeds without change, exactly like an absent id. `SessionLabelViews` reads the view from the Secrets `SessionAuthority` token. User freezes and the labelled-address reservation stay installation-wide for coin safety and address reuse prevention.

An empty match is a successful read. Consumers decide whether a read failure should preserve existing UI state or fall back to empty enrichment. Receive suggestions use the address filter because a BIP-21 message is visible to the payer.

The sync and wallet callbacks are resolved lazily. Wallet-owned outpoint reads for freeze validation run in the foreground inventory session from wallet resolution through publication of the loaded outpoints. This read guard does not authorize the subsequent freeze write. The app composes the reserved-address and Payjoin adapters through `package:labels/setup.dart`.

Labels owns one encrypted schema-1 store for labels. A user freeze is the BIP329 `spendable: false` flag on an output record (origin = the freezing wallet id, `''` when unattributed), so it travels with the BIP329 export and the metadata backup; trashing a label never lifts it. The legacy `frozen_utxos` rows are imported as such records. Labels belong to their view, while freezes are installation-wide: reading covers every view, freezing flags the output records of every attribution across views, and a textless freeze marker lives in the default view `all`, which the custody inventory creates. The foreground coordinator imports raw rows into that view, verifies them and preserves the labels AUTOINCREMENT high-water state in the same transaction as its sole readiness receipt. A missing receipt, conflicting preexisting state, invalid sequence or unavailable key blocks opening. The historical database and migrations are retained for unported owners; no legacy deletion occurs.

`setupLabels` registers the opened capability and its owner-built freeze/reservation ports. Sync spending checks, BIP-329 operations and Payjoin labels share that same authority. Unavailable freeze storage remains a failure, never an empty set. The native worker uses Flutter's platform messenger for the Secrets key capability; lifecycle admission remains held until native close acknowledgment. Test-only injected construction is available exclusively from `testing.dart`.
