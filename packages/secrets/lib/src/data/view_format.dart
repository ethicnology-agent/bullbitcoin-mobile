import 'package:primitives/primitives.dart';

import '../domain/domain.dart';
import 'secrets_database.dart';

/// Checks the layout invariants of the supported format, in every opener:
/// at least one view, every view's credential an existing row or absent, and
/// a single access state. Anything else is [DatabaseViewsUnsupported], which
/// is not a damaged file and never starts a recovery.
Future<Result<void, DatabaseOpenFailure>> checkSupportedViewFormat(
  SecretsDatabase database,
) async {
  final views = await database.customSelect('''
      SELECT v.id AS id,
             v.credential_id AS credential_id,
             EXISTS (SELECT 1 FROM credentials c WHERE c.id = v.credential_id)
               AS credential_exists
      FROM views v
      ''').get();
  final states = await database
      .customSelect('SELECT COUNT(*) AS n FROM access_state')
      .getSingle();
  if (states.read<int>('n') != 1 || views.isEmpty) {
    return const Err(DatabaseViewsUnsupported());
  }
  for (final view in views) {
    final credential = view.read<String?>('credential_id');
    if (credential != null && view.read<int>('credential_exists') != 1) {
      return const Err(DatabaseViewsUnsupported());
    }
  }
  return const Ok(null);
}
