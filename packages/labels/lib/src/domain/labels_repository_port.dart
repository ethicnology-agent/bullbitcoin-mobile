import 'package:labels/src/domain/label_entity.dart';
import 'package:labels/src/domain/label_failure.dart';
import 'package:labels/src/domain/new_label.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

/// Labels of the view in use, captured once per call. Every method except
/// [fetchByReferenceInEveryView] returns `Err(LabelsSessionFailure())` when no
/// session is open or when it changed before the call finished; a write is
/// then rolled back. Storage exceptions still propagate to the use case.
abstract class LabelsRepositoryPort {
  @useResult
  Future<Result<LabelEntity, LabelFailure>> store(NewLabel newLabel);

  @useResult
  Future<Result<List<LabelEntity>, LabelFailure>> fetchByLabel(String label);

  @useResult
  Future<Result<List<LabelEntity>, LabelFailure>> fetchByReference(
    String reference,
  );

  /// Labels of [reference] in every view, without a session: only for the
  /// address-reservation check, which must keep a labelled address out of
  /// reuse whichever view labelled it.
  Future<List<LabelEntity>> fetchByReferenceInEveryView(String reference);

  @useResult
  Future<Result<LabelEntity?, LabelFailure>> fetchById(int id);

  @useResult
  Future<Result<void, LabelFailure>> trash(int id);

  @useResult
  Future<Result<List<LabelEntity>, LabelFailure>> fetchAll();

  /// Reads the view's labels and builds a result from them with [use], under
  /// one captured view: the result is refused when the session changed at any
  /// point before [use] finished.
  @useResult
  Future<Result<T, LabelFailure>> withAll<T>(
    Future<T> Function(List<LabelEntity> labels) use,
  );

  /// Stores every label or none, then runs [then] after the commit under the
  /// same captured view: a session change before [then] finished is
  /// `LabelsSessionFailure`, and the labels stay stored. [then] receives the
  /// check of that view, to ask at each of its own writes.
  @useResult
  Future<Result<T, LabelFailure>> storeAll<T>(
    List<NewLabel> labels, {
    required Future<T> Function(bool Function() isCurrent) then,
  });
}
