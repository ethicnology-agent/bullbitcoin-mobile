part of 'secrets_inventory.dart';

/// Captures foreground view authority without exposing key material.
final class ActiveViewScope {
  final SecretsInventory _inventory;

  const ActiveViewScope._(this._inventory);

  ActiveView? capture() {
    final token = _inventory._authority.current;
    return token == null ? null : ActiveView._(_inventory, token);
  }

  Stream<void> get changes => Stream.multi((events) {
    final sessions = _inventory._authority.changes.listen(
      (_) => events.addSync(null),
    );
    final activation = mirageActivationChanges.listen((_) => events.add(null));
    events.onCancel = () async {
      await sessions.cancel();
      await activation.cancel();
    };
  });

  /// Emits at policy activation, on startup with Mirage active, and when
  /// the notification policy cannot be read.
  Stream<void> get mirageActivationChanges => Stream.multi((events) {
    final access = _inventory._store.database;
    final changes = access
        .select(access.accessState)
        .watchSingle()
        .map((state) => state.mirageActive)
        .distinct()
        .where((active) => active)
        .listen(
          (_) => events.add(null),
          onError: (Object _, StackTrace _) => events.add(null),
        );
    events.onCancel = changes.cancel;
  });

  Future<Result<bool, SecretFailure>> mirageActive() =>
      _readMirageActive(_inventory._store.database);
}

/// Membership reads for one authentication. Revocation is permanent.
final class ActiveView {
  final SecretsInventory _inventory;
  final SessionToken token;

  const ActiveView._(this._inventory, this.token);

  ViewId get id => ViewId(token.activeView);
  bool get isCurrent => _inventory._authority.isCurrent(token);

  Future<Result<T, SecretFailure>> _read<T>(
    Future<Result<T, SecretFailure>> Function(String) read,
  ) async {
    if (!isCurrent) return const Err(inventorySessionChangedFailure);
    final result = await read(token.activeView);
    return isCurrent ? result : const Err(inventorySessionChangedFailure);
  }

  Future<Result<bool, SecretFailure>> holdsWallet(String walletId) => _read(
    (view) => _inventory._wallets
        .walletIds(view, walletId: walletId)
        .then((result) => result.map((ids) => ids.isNotEmpty)),
  );

  Future<Result<List<String>, SecretFailure>> walletIds() =>
      _read(_inventory._wallets.walletIds);

  Future<Result<bool, SecretFailure>> holdsSeed(Fingerprint fingerprint) =>
      _read(
        (_) async =>
            (await _inventory._seedsOf(token))
                .map((members) => members.contains(fingerprint.hex)),
      );

  Future<Result<bool, SecretFailure>> isSoleView() => _read(
    (view) => boundary(() async {
      final database = _inventory._store.database;
      final rows = await database.select(database.views).get();
      if (!rows.any((row) => row.id == view)) {
        throw const FormatException('Active view missing');
      }
      return rows.length == 1;
    }, orElse: FetchSecretFailure.new),
  );
}

Future<Result<bool, SecretFailure>> _readMirageActive(
  SecretsDatabase database,
) => boundary(() async {
  final row = await database.select(database.accessState).getSingleOrNull();
  if (row == null) throw const FormatException('Access state missing');
  return row.mirageActive;
}, orElse: FetchSecretFailure.new);
