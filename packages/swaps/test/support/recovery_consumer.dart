import 'package:swaps/swaps.dart';

/// A consumer can obtain the view-scoped commands from the public library.
(SwapRestore, SwapRescue) recoveryCommands(Swaps swaps) => (swaps, swaps);

/// Even dynamic dispatch through the published resolver must have no
/// unscoped recovery commands.
Object? rawRestore(SwapLockupRecorder resolver) =>
    (resolver as dynamic).restore();

Object? rawRescue(SwapLockupRecorder resolver, RestoredSwap restored) =>
    (resolver as dynamic).rescue(
      restored,
      walletId: 'wallet',
      holds: (String _) => throw StateError('unscoped wallet check reached'),
      confirm: (Set<String> _) =>
          throw StateError('unscoped confirmation reached'),
    );

Object? rawUpdates(Object handle) => (handle as dynamic).updates;
