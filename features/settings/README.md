# Settings

`SettingsFeature.mount` owns the settings hub, its search and the settings routes it mounts. The member also owns support entry points and the wallet settings detail, discovery and deletion flow.

## Dependencies

- `bull_exchange` supplies typed support chat navigation and the chat UI.
- `secrets` supplies admitted wallet metadata and the custody coordinator, which deletes a removed wallet's native store, seed and signer-device association once nothing holds them. `signers` supplies device metadata.
- `swaps` supplies pending transfers and orders. A failed read is not proof that deleting a wallet is safe.
- `bull_ark` supplies the published Settings UI.
- `wallet_import` supplies typed import navigation, `send` supplies signed-transaction navigation, and `receive` supplies the Payjoin disclosure widget. The app's route composition is described in [ARCHITECTURE.md](../../ARCHITECTURE.md).
- `views` supplies typed Mirage navigation for the developer-mode Wallet entry and search result.
