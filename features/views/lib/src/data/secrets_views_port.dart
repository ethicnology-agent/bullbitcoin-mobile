import 'dart:async';

import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart'
    show
        BackupRequiredFailure,
        InvalidViewNameFailure,
        LastViewFailure,
        PinCooldownFailure,
        PinRejectedFailure,
        PinTooLongFailure,
        PinTooShortFailure,
        SecretFailure,
        UseSecretFailure,
        ViewInUseFailure,
        ViewNotOpenFailure;
import 'package:secrets/storage.dart';

import '../domain/entities/new_view_protection.dart';
import '../domain/entities/view_selection.dart';
import '../domain/entities/view_wallet.dart';
import '../domain/views_failure.dart';
import '../domain/views_port.dart';

/// The views of the live session, through the inventory that owns them.
///
/// Operations the inventory does not publish yet answer
/// [ViewsUnsupportedFailure] and write nothing; the README lists them under
/// "Pending wiring".
final class SecretsViewsPort implements ViewsPort {
  final SecretsInventory _inventory;
  final _changes = StreamController<void>.broadcast();
  late final StreamSubscription<bool> _lock;

  final _background = BackgroundWrites();

  SecretsViewsPort(this._inventory) {
    // Emits on a lock and on every switch of view; only a lock ends what
    // this session wrote.
    _lock = _inventory.lockedChanges.listen((locked) {
      _background.onSessionChange(locked: locked);
      _changes.add(null);
    });
  }

  @override
  List<ViewSummary> get views =>
      _background.apply(_inventory.openedViews?.views ?? const []);

  @override
  ViewId? get active => _inventory.activeView;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<Result<List<ViewWallet>, ViewsFailure>> wallets() async =>
      switch (_map(await _inventory.listWallets())) {
        Ok(:final value) => viewWalletsOf(value),
        Err(:final failure) => Err(failure),
      };

  /// The inventory reads the seeds of the view in use only, so with
  /// [everyView] this answers for that view; the first PIN checks every view
  /// again when it writes.
  @override
  Future<Result<List<Fingerprint>, ViewsFailure>> unbacked({
    required Set<Fingerprint> secrets,
    required bool everyView,
  }) async => _map(await _inventory.unbackedSecrets()).map(
    (missing) => everyView
        ? missing
        : [
            for (final seed in missing)
              if (secrets.contains(seed)) seed,
          ],
  );

  @override
  Future<Result<void, ViewsFailure>> activate(ViewId id) async =>
      _published(await _run((opened, session) => opened.activate(id)));

  @override
  Future<Result<ViewSummary, ViewsFailure>> create({
    required String name,
    required ViewSelection selection,
    required NewViewProtection protection,
  }) async {
    final ViewProtection stored;
    switch (protection) {
      case InheritedPin():
        stored = const ViewProtection.inherit();
      case OwnPin(:final pin):
        stored = ViewProtection.pin(pin);
      // The first PIN and the creation must commit together, which the
      // inventory does not offer yet.
      case EveryViewPin() || SplitPins():
        return const Err(ViewsUnsupportedFailure());
    }
    return _published(
      await _run(
        (opened, session) => opened
            .administration(session)
            .create(
              name: name,
              secrets: selection.secrets,
              publicWallets: selection.publicWallets,
              protection: stored,
            ),
      ),
    );
  }

  /// The inventory changes the PIN of the view in use together with the
  /// views sharing it, never of one view alone.
  @override
  Future<Result<void, ViewsFailure>> setPin(ViewId id, String pin) async =>
      const Err(ViewsUnsupportedFailure());

  @override
  Future<Result<void, ViewsFailure>> rename(ViewId id, String name) async =>
      _published(
        await _run(
          (opened, session) => opened.administration(session).rename(id, name),
        ),
      );

  @override
  Future<Result<void, ViewsFailure>> delete(ViewId id) async => _published(
    await _run((opened, session) => opened.administration(session).delete(id)),
  );

  @override
  Future<Result<void, ViewsFailure>> setBackground(bool enabled) async {
    // The write applies to the view in use when the command starts; record
    // it there even if another view is in use by the time it answers.
    final id = _inventory.activeView;
    final session = _background.session;
    final result = _map(await _inventory.setBackgroundEnabled(enabled));
    _background.record(
      startedIn: id,
      session: session,
      succeeded: result is Ok,
      enabled: enabled,
    );
    return _published(result);
  }

  /// Takes the opened views at the time of the command: a handle kept across
  /// a lock or a switch would be stale.
  Future<Result<T, ViewsFailure>> _run<T>(
    Future<Result<T, SecretFailure>> Function(
      OpenedViews opened,
      SessionToken session,
    )
    action,
  ) async {
    final opened = _inventory.openedViews;
    final session = _inventory.foregroundSession.capture();
    if (opened == null || session == null) {
      return const Err(ViewsUnavailableFailure());
    }
    return _map(await action(opened, session));
  }

  Result<T, ViewsFailure> _published<T>(Result<T, ViewsFailure> result) {
    if (result is Ok) _changes.add(null);
    return result;
  }

  Result<T, ViewsFailure> _map<T>(Result<T, SecretFailure> result) =>
      switch (result) {
        Ok(:final value) => Ok(value),
        Err(:final failure) => Err(viewsFailureOf(failure)),
      };

  Future<void> close() async {
    await _lock.cancel();
    await _changes.close();
  }
}

/// The failure the screens show for an inventory refusal. Every refusal of a
/// proposed PIN becomes the same neutral failure; a storage fault stays a
/// visible, generic one. No failure tells whether another view holds a seed
/// or a wallet: a refusal that depends on it, which the inventory still
/// returns until deletion is deferred, reads as the generic failure.
@visibleForTesting
ViewsFailure viewsFailureOf(SecretFailure failure) => switch (failure) {
  LastViewFailure() => const ViewsLastViewFailure(),
  ViewInUseFailure() => const ViewsInUseFailure(),
  InvalidViewNameFailure() => const ViewsInvalidNameFailure(),
  PinTooShortFailure() ||
  PinTooLongFailure() ||
  PinRejectedFailure() => const ViewsPinRefusedFailure(),
  PinCooldownFailure(:final remaining) => ViewsPinCooldownFailure(remaining),
  BackupRequiredFailure(:final missing) => ViewsBackupRequiredFailure(missing),
  UseSecretFailure() || ViewNotOpenFailure() => const ViewsUnavailableFailure(),
  _ => const ViewsUnexpectedFailure(),
};

/// The wallets as the screens name them. A stored seed fingerprint that does
/// not parse makes the whole read fail visibly: dropping the wallet would show
/// a view without it as if it held none.
@visibleForTesting
Result<List<ViewWallet>, ViewsFailure> viewWalletsOf(
  List<RegisteredWallet> wallets,
) {
  final named = <ViewWallet>[];
  for (final wallet in wallets) {
    final stored = wallet.secretFingerprint;
    final secret = stored == null ? null : Fingerprint.tryParse(stored);
    if (stored != null && secret == null) {
      return const Err(ViewsUnexpectedFailure());
    }
    named.add(
      ViewWallet(
        id: wallet.id,
        label: wallet.label,
        network: tryNetworkFromPersistenceCode(wallet.network),
        secret: secret,
      ),
    );
  }
  return Ok(List.unmodifiable(named));
}

/// The background switches this session wrote, per view, which the
/// inventory's summaries do not reread. A switch of view keeps them; a lock
/// forgets them, as the next session reads the stored values afresh.
@visibleForTesting
final class BackgroundWrites {
  final _written = <ViewId, bool>{};

  /// Counts the locks; a write answering after one belongs to a session
  /// that is over.
  int _session = 0;

  /// The session a write starts in, to hand back to [record].
  int get session => _session;

  void remember(ViewId id, {required bool enabled}) => _written[id] = enabled;

  /// Records a write under the view in use when it started, [startedIn],
  /// whichever view is in use when it answers, unless the app locked since
  /// [session].
  void record({
    required ViewId? startedIn,
    required int session,
    required bool succeeded,
    required bool enabled,
  }) {
    if (!succeeded || startedIn == null || session != _session) return;
    remember(startedIn, enabled: enabled);
  }

  void onSessionChange({required bool locked}) {
    if (!locked) return;
    _session++;
    _written.clear();
  }

  List<ViewSummary> apply(List<ViewSummary> views) {
    var result = views;
    for (final MapEntry(key: id, value: enabled) in _written.entries) {
      result = withBackground(result, id, enabled: enabled);
    }
    return result;
  }
}

/// [views] with the background switch of [id] set to [enabled].
@visibleForTesting
List<ViewSummary> withBackground(
  List<ViewSummary> views,
  ViewId id, {
  required bool enabled,
}) => List.unmodifiable([
  for (final view in views)
    view.id == id
        ? ViewSummary(
            id: view.id,
            name: view.name,
            isProtected: view.isProtected,
            backgroundEnabled: enabled,
          )
        : view,
]);
