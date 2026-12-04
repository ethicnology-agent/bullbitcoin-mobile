import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/secrets.dart' show SecretFailure;

import '../domain/ports/silent_view_scope.dart';
import '../domain/silent_failure.dart';

final class SecretsSilentViewScope implements SilentViewScope {
  final ActiveViewScope _scope;
  const SecretsSilentViewScope(this._scope);

  Future<Result<bool, SilentFailure>> _read(
    Future<Result<bool, SecretFailure>> Function(ActiveView) read,
  ) async {
    final view = _scope.capture();
    if (view == null) return const Err(_unavailable);
    return (await read(view)).mapErr((_) => _unavailable);
  }

  @override
  Future<Result<bool, SilentFailure>> holdsSeed(Fingerprint fingerprint) =>
      _read((view) => view.holdsSeed(fingerprint));

  @override
  Future<Result<bool, SilentFailure>> isSoleView() =>
      _read((view) => view.isSoleView());

  @override
  Future<Result<bool, SilentFailure>> isLegacyView() async {
    final view = _scope.capture();
    return view == null
        ? const Err(_unavailable)
        : Ok(view.id.value == defaultViewId);
  }
}

const _unavailable = SilentUnexpected('Wallet view unavailable');
