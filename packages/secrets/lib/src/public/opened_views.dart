part of 'secrets_inventory.dart';

/// The outcome of one authentication: the attempt it counted, and the views it
/// opened when it was accepted.
final class ViewAuthentication {
  final AccessAttempt attempt;

  /// Null unless [attempt] was accepted.
  final OpenedViews? views;

  const ViewAuthentication._(this.attempt, this.views);
}

/// The views the authentications of one session opened, and the only way to
/// choose which one is in use. It lives until the inventory locks.
///
/// Holding a view id is not holding the view: [activate] refuses an id this
/// session never opened, whether or not such a view exists, and a value kept
/// across a lock is refused even after the next unlock.
final class OpenedViews {
  final SecretsInventory _inventory;
  final int _epoch;

  const OpenedViews._(this._inventory, this._epoch);

  /// Administration tied to the session the caller used for its decision.
  /// A lock or view switch invalidates the capability.
  ViewAdministration administration(SessionToken session) =>
      ViewAdministration._(_inventory, this, session);

  /// The views opened so far, by name. Empty once the session is over.
  List<ViewSummary> get views =>
      _inventory._epoch == _epoch ? _inventory._openedViews : const [];

  /// Puts [id] in use. The previous view's handles and pending reads stop
  /// working at once: this opens a new session generation. The caller must
  /// supply the session it used to choose [id].
  @useResult
  Future<Result<ViewSummary, SecretFailure>> activate(
    ViewId id, {
    required SessionToken session,
  }) async {
    if (_inventory._pendingDrain != null) {
      return const Err(inventoryLockedFailure);
    }
    if (_inventory._epoch != _epoch ||
        !_inventory._authority.isCurrent(session)) {
      return const Err(inventorySessionChangedFailure);
    }
    for (final view in _inventory._openedViews) {
      if (view.id == id) {
        // Reads and writes still running for the previous view must not
        // publish into this one.
        _inventory._session++;
        await _inventory._startSession(view);
        return Ok(view);
      }
    }
    return const Err(viewNotOpenFailure);
  }
}

/// Changes to the set of views. Every view it names must be one the session
/// opened, and what a new view holds comes from the view in use.
final class ViewAdministration {
  final SecretsInventory _inventory;
  final OpenedViews _views;
  final SessionToken _token;

  const ViewAdministration._(this._inventory, this._views, this._token);

  /// A command needs the live token it was taken with, in the epoch of the
  /// opening that produced it.
  bool get _stale => _inventory._epoch != _views._epoch || !_stillCurrent();

  bool _opened(ViewId id) => _views.views.any((view) => view.id == id);

  bool _stillCurrent() => _inventory._authority.isCurrent(_token);

  /// Makes a view and puts it among the opened views. [secrets] and
  /// [publicWallets] must belong to the view in use.
  ///
  /// By default the view takes the PIN of the view in use, or none when the
  /// installation has no PIN. [ViewProtection.pin] gives it a PIN of its own:
  /// refused with [FirstPinRequiredFailure] before the first PIN, otherwise a
  /// proposal that waits for the cooldown ([PinCooldownFailure]), spends one
  /// attempt and shares the row of a credential with the same PIN without
  /// opening that credential's views. A protected new view needs a tested
  /// backup of the seeds it receives. Two protected views turn Mirage on.
  @useResult
  Future<Result<ViewSummary, SecretFailure>> create({
    required String name,
    Set<Fingerprint> secrets = const {},
    Set<String> publicWallets = const {},
    ViewProtection protection = const ViewProtection.inherit(),
  }) async {
    if (_stale) return const Err(inventorySessionChangedFailure);
    final result = await CustodyLock.run(
      () => _inventory._inSession(
        (_, view) async => (await _inventory._administration.create(
          source: view,
          name: name,
          secrets: secrets,
          publicWallets: publicWallets,
          protection: protection,
          stillCurrent: _stillCurrent,
        )).map((summary) => summary),
        preserveCommittedCommand: true,
        expect: _token,
      ),
    );
    if (result case Ok(:final value) when !_stale) {
      _inventory._mergeOpened([value]);
      if (protection is FirstViewPin) await _inventory._refreshOpened();
    }
    return result;
  }

  /// Sets the PIN of one opened view. First protection covers every view.
  @useResult
  Future<Result<void, SecretFailure>> setPin(ViewId id, String pin) async {
    if (_stale) return const Err(inventorySessionChangedFailure);
    if (!_opened(id)) return const Err(viewNotOpenFailure);
    final result = await _inventory._inSession(
      (_, _) => _inventory._access.replaceCredential(pin, id.value),
      preserveCommittedCommand: true,
      expect: _token,
    );
    if (result is Ok && !_stale) await _inventory._refreshOpened();
    return result;
  }

  @useResult
  Future<Result<void, SecretFailure>> rename(ViewId id, String name) async {
    if (_stale) return const Err(inventorySessionChangedFailure);
    if (!_opened(id)) return const Err(viewNotOpenFailure);
    final result = await _inventory._inSession(
      (_, _) => _inventory._administration.rename(id.value, name),
      preserveCommittedCommand: true,
      expect: _token,
    );
    if (result is Ok && !_stale) {
      _inventory._openedViews = List.unmodifiable([
        for (final view in _inventory._openedViews)
          view.id == id
              ? ViewSummary(
                  id: view.id,
                  name: name.trim(),
                  isProtected: view.isProtected,
                  backgroundEnabled: view.backgroundEnabled,
                )
              : view,
      ]);
    }
    return result;
  }

  /// Deletes a view other than the one in use, and never the last one.
  @useResult
  Future<Result<void, SecretFailure>> delete(ViewId id) async {
    if (_stale) return const Err(inventorySessionChangedFailure);
    if (!_opened(id)) return const Err(viewNotOpenFailure);
    final inUse = _inventory._authority.current?.activeView;
    if (inUse == id.value) return const Err(viewInUseFailure);
    final result = await CustodyLock.run(
      () => _inventory._inSession(
        (_, _) => _inventory._administration.delete(
          id.value,
          dependencies: _inventory._viewWalletDependencies,
          stillCurrent: _stillCurrent,
        ),
        preserveCommittedCommand: true,
        expect: _token,
      ),
    );
    if (result is Ok && !_stale) {
      _inventory._openedViews = List.unmodifiable([
        for (final view in _inventory._openedViews)
          if (view.id != id) view,
      ]);
    }
    return result;
  }

  /// Adds a seed of the view in use to another opened view.
  @useResult
  Future<Result<void, SecretFailure>> attach(
    Fingerprint secret, {
    required ViewId to,
  }) async {
    if (_stale) return const Err(inventorySessionChangedFailure);
    if (!_opened(to)) return const Err(viewNotOpenFailure);
    return CustodyLock.run(
      () => _inventory._inSession(
        (_, view) => _inventory._administration.attach(
          source: view,
          target: to.value,
          secret: secret,
          stillCurrent: _stillCurrent,
        ),
        preserveCommittedCommand: true,
        expect: _token,
      ),
    );
  }

  /// Removes a seed and its wallets from the view in use, once its tested
  /// backup is verified and its wallets have no removal veto in this view.
  @useResult
  Future<Result<void, SecretFailure>> detach(Fingerprint secret) async {
    if (_stale) return const Err(inventorySessionChangedFailure);
    return CustodyLock.run(
      () => _inventory._inSession(
        (_, view) => _inventory._administration.detach(
          view: view,
          secret: secret,
          dependencies: _inventory._viewWalletDependencies,
          stillCurrent: _stillCurrent,
        ),
        preserveCommittedCommand: true,
        expect: _token,
      ),
    );
  }
}
