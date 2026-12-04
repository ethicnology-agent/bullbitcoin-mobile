import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart';

import '../domain/recoverbull_failure.dart';
import '../domain/recoverbull_view_scope.dart';

final class SecretsRecoverBullViewScope implements RecoverBullViewScope {
  final ActiveViewScope _scope;
  const SecretsRecoverBullViewScope(this._scope);

  @override
  Stream<void> get changes => _scope.changes;

  @override
  Future<Result<RecoverBullView, RecoverBullFailure>> current() async {
    final view = _scope.capture();
    return view == null
        ? const Err(VaultKeystoreLockedFailure())
        : Ok(_RecoverBullView(view));
  }
}

final class _RecoverBullView implements RecoverBullView {
  final ActiveView _view;
  const _RecoverBullView(this._view);

  @override
  bool get isCurrent => _view.isCurrent;

  @override
  Future<Result<bool, RecoverBullFailure>> holdsSeed(
    Fingerprint fingerprint,
  ) async =>
      (await _view.holdsSeed(fingerprint))
          .mapErr((_) => const VaultStorageFailure());

  @override
  Future<Result<bool, RecoverBullFailure>> holdsWholeInstallation() async =>
      (await _view.isSoleView()).mapErr((_) => const VaultStorageFailure());
}
