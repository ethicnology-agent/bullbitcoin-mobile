import 'dart:async';

import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart'
    show
        AccessRefusedFailure,
        BackupRequiredFailure,
        InvalidViewNameFailure,
        LastViewFailure,
        SecretFailure,
        UseSecretFailure,
        ViewHoldsSecretsFailure,
        ViewInUseFailure,
        ViewNotOpenFailure;
import 'package:secrets/storage.dart';

import '../domain/entities/view_pin_plan.dart';
import '../domain/entities/view_selection.dart';
import '../domain/entities/view_wallet.dart';
import '../domain/views_failure.dart';
import '../domain/views_port.dart';

/// The views of the live session, through the inventory that owns them.
final class SecretsViewsPort implements ViewsPort {
  final SecretsInventory _inventory;
  final _changes = StreamController<void>.broadcast();
  late final StreamSubscription<bool> _lock;

  SecretsViewsPort(this._inventory) {
    _lock = _inventory.lockedChanges.listen((_) => _changes.add(null));
  }

  @override
  List<ViewSummary> get views => _inventory.openedViews?.views ?? const [];

  @override
  ViewId? get active => _inventory.activeView;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<Result<List<ViewWallet>, ViewsFailure>> wallets() async =>
      _map(await _inventory.listWallets())
          .map((wallets) => [for (final wallet in wallets) ?_wallet(wallet)]);

  /// A wallet whose stored seed fingerprint does not parse cannot be named
  /// as a member, so it is not offered.
  ViewWallet? _wallet(RegisteredWallet wallet) {
    final stored = wallet.secretFingerprint;
    final secret = stored == null ? null : Fingerprint.tryParse(stored);
    if (stored != null && secret == null) return null;
    return ViewWallet(
      id: wallet.id,
      label: wallet.label,
      network: tryNetworkFromPersistenceCode(wallet.network),
      secret: secret,
    );
  }

  @override
  Future<Result<void, ViewsFailure>> activate(ViewId id) async =>
      _published(await _run((opened) => opened.activate(id)));

  @override
  Future<Result<ViewSummary, ViewsFailure>> create(
    String name, {
    required ViewSelection selection,
    required ViewPinPlan plan,
    List<String> pins = const [],
    String? currentPin,
  }) async {
    final protection = _protection(plan, pins);
    if (protection == null) return const Err(ViewsUnexpectedFailure());
    return _published(
      await _run(
        (opened) => opened.administration.create(
          name: name,
          secrets: selection.secrets,
          publicWallets: selection.publicWallets,
          protection: protection,
          currentPin: currentPin,
        ),
      ),
    );
  }

  /// The inventory's protection for [plan], or null when [pins] do not fit.
  static ViewProtection? _protection(ViewPinPlan plan, List<String> pins) =>
      switch ((plan, pins)) {
        (ViewPinPlan.none || ViewPinPlan.inherit, []) =>
          const ViewProtection.inherit(),
        (ViewPinPlan.everyView, [final pin]) => ViewProtection.everyView(pin),
        (ViewPinPlan.split, [final everyView, final own]) =>
          ViewProtection.split(everyView: everyView, own: own),
        (ViewPinPlan.own, [final pin]) => ViewProtection.own(pin),
        _ => null,
      };

  @override
  Future<Result<List<Fingerprint>, ViewsFailure>> unbackedFor(
    Set<Fingerprint> secrets, {
    required bool withPin,
  }) => _run(
    (opened) =>
        opened.administration.unbackedFor(secrets: secrets, withPin: withPin),
  );

  @override
  Future<Result<void, ViewsFailure>> setPin(
    ViewId id, {
    required String pin,
    required String currentPin,
  }) async => _published(
    await _run(
      (opened) => opened.administration.setPin(id, pin, currentPin: currentPin),
    ),
  );

  @override
  Future<Result<void, ViewsFailure>> rename(ViewId id, String name) async =>
      _published(
        await _run((opened) => opened.administration.rename(id, name)),
      );

  @override
  Future<Result<void, ViewsFailure>> delete(ViewId id) async =>
      _published(await _run((opened) => opened.administration.delete(id)));

  @override
  Future<Result<void, ViewsFailure>> setBackground(bool enabled) async =>
      _published(_map(await _inventory.setBackgroundEnabled(enabled)));

  Future<Result<T, ViewsFailure>> _run<T>(
    Future<Result<T, SecretFailure>> Function(OpenedViews opened) action,
  ) async {
    final opened = _inventory.openedViews;
    if (opened == null) return const Err(ViewsUnavailableFailure());
    return _map(await action(opened));
  }

  Result<T, ViewsFailure> _published<T>(Result<T, ViewsFailure> result) {
    if (result is Ok) _changes.add(null);
    return result;
  }

  Result<T, ViewsFailure> _map<T>(Result<T, SecretFailure> result) =>
      switch (result) {
        Ok(:final value) => Ok(value),
        Err(:final failure) => Err(switch (failure) {
          LastViewFailure() => const ViewsLastViewFailure(),
          ViewHoldsSecretsFailure() => const ViewsHoldsSecretsFailure(),
          ViewInUseFailure() => const ViewsInUseFailure(),
          InvalidViewNameFailure() => const ViewsInvalidNameFailure(),
          AccessRefusedFailure() => const ViewsPinRefusedFailure(),
          BackupRequiredFailure(:final missing) => ViewsBackupRequiredFailure(
            missing,
          ),
          UseSecretFailure() ||
          ViewNotOpenFailure() => const ViewsUnavailableFailure(),
          _ => const ViewsUnexpectedFailure(),
        }),
      };

  Future<void> close() async {
    await _lock.cancel();
    await _changes.close();
  }
}
