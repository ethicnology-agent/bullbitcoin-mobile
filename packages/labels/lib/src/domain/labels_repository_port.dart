import 'package:labels/src/domain/label_entity.dart';
import 'package:labels/src/domain/new_label.dart';

/// Labels of the view in use, captured once per call. Every method except
/// [fetchByReferenceInEveryView] throws `LabelSessionException` when no
/// session is open or when it changed before the call finished.
abstract class LabelsRepositoryPort {
  Future<LabelEntity> store(NewLabel newLabel);

  Future<List<LabelEntity>> fetchByLabel(String label);

  Future<List<LabelEntity>> fetchByReference(String reference);

  /// Labels of [reference] in every view, without a session: only for the
  /// address-reservation check, which must keep a labelled address out of
  /// reuse whichever view labelled it.
  Future<List<LabelEntity>> fetchByReferenceInEveryView(String reference);

  Future<LabelEntity?> fetchById(int id);

  Future<void> trash(int id);

  Future<List<LabelEntity>> fetchAll();

  Future<void> storeAll(List<NewLabel> labels);
}
