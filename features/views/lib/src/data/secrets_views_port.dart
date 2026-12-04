import 'dart:async';

import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart'
    show
        BackupRequiredFailure,
        FirstPinRequiredFailure,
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
final class SecretsViewsPort implements ViewsPort {
  final SecretsInventory _inventory;
  final _changes = StreamController<void>.broadcast();
  late final StreamSubscription<void> _catalogue;

  SecretsViewsPort(this._inventory) {
    _catalogue = _inventory.walletCatalogue.changes.listen(
      (_) => _changes.add(null),
    );
  }

  @override
  List<ViewSummary> get views => _inventory.openedViews?.views ?? const [];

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

  @override
  Future<Result<List<Fingerprint>, ViewsFailure>> unbacked({
    required Set<Fingerprint> secrets,
    required bool everyView,
  }) async => _map(await _inventory.unbackedSecrets(everyView: everyView)).map(
    (missing) => everyView
        ? missing
        : [
            for (final seed in missing)
              if (secrets.contains(seed)) seed,
          ],
  );

  @override
  Future<Result<void, ViewsFailure>> activate(ViewId id) async => _published(
    await _run(
      (opened, session) => id == active
          ? Future.value(const Ok(null))
          : opened.activate(id, session: session),
    ),
  );

  @override
  Future<Result<ViewSummary, ViewsFailure>> create({
    required String name,
    required ViewSelection selection,
    required NewViewProtection protection,
  }) async {
    final stored = switch (protection) {
      InheritedPin() => const ViewProtection.inherit(),
      OwnPin(:final pin) => ViewProtection.pin(pin),
      EveryViewPin(:final pin) => ViewProtection.first(pin),
      SplitPins(:final everyView, :final own) => ViewProtection.first(
        everyView,
        own: own,
      ),
    };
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

  @override
  Future<Result<void, ViewsFailure>> setPin(ViewId id, String pin) async =>
      _published(
        await _run(
          (opened, session) => opened.administration(session).setPin(id, pin),
        ),
      );

  @override
  Future<Result<void, ViewsFailure>> rename(ViewId id, String name) async =>
      _published(
        await _run(
          (opened, session) => opened.administration(session).rename(id, name),
        ),
      );

  @override
  Future<Result<void, ViewsFailure>> delete(ViewId id) async => _published(
    (await _run((opened, session) => opened.administration(session).delete(id)))
        .mapErr(
          (failure) => switch (failure) {
            ViewsBackupRequiredFailure() =>
              const ViewsDeleteBackupRequiredFailure(),
            _ => failure,
          },
        ),
  );

  @override
  Future<Result<void, ViewsFailure>> setBackground(bool enabled) async =>
      _published(
        await _run(
          (_, session) =>
              _inventory.setBackgroundEnabled(enabled, session: session),
        ),
      );

  Future<Result<T, ViewsFailure>> _run<T>(
    Future<Result<T, SecretFailure>> Function(OpenedViews, SessionToken) action,
  ) async {
    final opened = _inventory.openedViews;
    final session = _inventory.foregroundSession.capture();
    if (opened == null || session == null) {
      return const Err(ViewsUnavailableFailure());
    }
    return _map(await action(opened, session));
  }

  Result<T, ViewsFailure> _published<T>(Result<T, ViewsFailure> result) {
    if (result is Ok && !_changes.isClosed) _changes.add(null);
    return result;
  }

  Result<T, ViewsFailure> _map<T>(Result<T, SecretFailure> result) =>
      switch (result) {
        Ok(:final value) => Ok(value),
        Err(:final failure) => Err(viewsFailureOf(failure)),
      };

  Future<void> close() async {
    await _catalogue.cancel();
    await _changes.close();
  }
}

/// A proposed PIN has one neutral refusal. Storage faults stay visible as a
/// generic failure.
@visibleForTesting
ViewsFailure viewsFailureOf(SecretFailure failure) => switch (failure) {
  LastViewFailure() => const ViewsLastViewFailure(),
  ViewInUseFailure() => const ViewsInUseFailure(),
  InvalidViewNameFailure() => const ViewsInvalidNameFailure(),
  FirstPinRequiredFailure() ||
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
