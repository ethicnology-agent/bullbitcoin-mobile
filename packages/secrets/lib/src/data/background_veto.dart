import 'package:drift/drift.dart' show Variable;

import 'secrets_database.dart';
import 'view_format.dart';

/// SQL condition, bound to [lockedBackgroundGate], that holds when the locked
/// background worker must stay silent (M5): the build supports multiple views
/// and at least one credential exists. It does not count views, so a protected
/// installation with one view answers the same as one with several.
const lockedBackgroundVetoSql =
    '(? = 1 AND EXISTS (SELECT 1 FROM credentials))';

/// The binding of [lockedBackgroundVetoSql]. A build without multiple views
/// binds false, so the condition never holds and nothing changes there.
Variable<bool> get lockedBackgroundGate =>
    Variable.withBool(multiViewSupported);

/// Whether the locked background worker must read no wallet descriptor and
/// create no notification producer (M5). A build without multiple views answers
/// false without reading the file; otherwise an unreadable answer is a veto.
Future<bool> lockedBackgroundVetoed(SecretsDatabase database) async {
  if (!multiViewSupported) return false;
  try {
    final row = await database
        .customSelect(
          'SELECT $lockedBackgroundVetoSql AS vetoed',
          variables: [lockedBackgroundGate],
          readsFrom: {database.credentials},
        )
        .getSingle();
    return row.read<bool>('vetoed');
  } on Object {
    return true;
  }
}
