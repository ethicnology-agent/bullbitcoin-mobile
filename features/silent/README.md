# Silent Payments

`package:silent/silent.dart` exposes the account capability, owned values and failures, and typed wallet and settings navigation. The host mounts the feature once through `package:silent/setup.dart`, supplies the exact-network default Bitcoin fingerprint and existing navigation and presentation callbacks, and installs the delegate from `package:silent/localizations.dart`.

The member owns the BWK account and its sessions, foreground scan and listener recovery, and the setup, wallet and settings screens. It resolves opaque secret handles through `Secrets` and uses the existing dedicated keychain capability; the extraction does not migrate account files or keychain entries.

## One instance per installation, owned by a seed

The account directory and its backend config form a single instance per installation. The config records the fingerprint of the seed the instance was created from, and the account always reopens from that seed. Every read, scan, display and command resolves the instance through the `SilentViewScope` the host passes to `SilentFeature.mount`: a view that does not hold the owner seed sees Silent Payments as not set up, its revoke changes nothing and its setup fails with the generic create failure. An instance stored before owners were recorded is adopted only by the legacy view, from its default Bitcoin seed of the instance's network; any other view leaves it hidden and untouched. A scope read failure is a generic failure, never "not set up". The host calls `SilentFeature.closeForViewChange` when the active view changes. Until the secrets view scope is wired, the shell passes `SilentUnscopedView`, which keeps the behaviour of an installation without views.
