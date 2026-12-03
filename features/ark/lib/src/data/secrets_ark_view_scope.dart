import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ActiveViewScope;

import '../domain/ark_failure.dart';
import '../domain/ark_view_scope.dart';

final class SecretsArkViewScope implements ArkViewScope {
  final ActiveViewScope _scope;

  const SecretsArkViewScope(this._scope);

  @override
  Future<Result<Object, ArkFailure>> session() async {
    final view = _scope.capture();
    return view == null
        ? const Err(ArkFeatureStorageFailure())
        : Ok(view.token);
  }

  @override
  Future<Result<bool, ArkFailure>> holdsSeed(Fingerprint parent) async {
    final view = _scope.capture();
    if (view == null) return const Err(ArkFeatureStorageFailure());
    return (await view.holdsSeed(parent))
        .mapErr((_) => const ArkFeatureStorageFailure());
  }
}
