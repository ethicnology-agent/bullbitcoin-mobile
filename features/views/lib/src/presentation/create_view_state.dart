import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewSummary;

import '../domain/entities/view_pin_plan.dart';
import '../domain/views_failure.dart';

/// Where the creation of a view stands.
enum CreateViewStep {
  /// Name and PIN choices.
  form,

  /// Seeds a new PIN would protect lack a tested backup.
  backup,

  /// The PIN of the view in use, before a PIN of the new view's own.
  currentPin,

  /// The new PIN or PINs, each confirmed.
  newPins,

  /// The view exists.
  done,
}

/// The creation of a view. Immutable and PIN-free: the PINs live only in the
/// flow widget that asks them.
final class CreateViewState {
  final CreateViewStep step;

  /// Whether the views already have a PIN, which every view then shares.
  final bool protectedNow;

  /// "Protect with a PIN", only while no view has one.
  final bool protect;

  /// "Use a different PIN".
  final bool different;
  final String name;

  /// The seeds to back up first, exactly as the inventory listed them.
  final List<Fingerprint> missing;
  final bool busy;
  final ViewsFailure? failure;
  final ViewSummary? created;

  const CreateViewState({
    required this.protectedNow,
    this.step = CreateViewStep.form,
    this.protect = false,
    this.different = false,
    this.name = '',
    this.missing = const [],
    this.busy = false,
    this.failure,
    this.created,
  });

  ViewPinPlan get plan => ViewPinPlan.of(
    protectedNow: protectedNow,
    protect: protect,
    different: different,
  );

  /// Whether the PIN is on for the new view, either way.
  bool get pinOn => protectedNow || protect;

  /// [failure] and [created] are replaced when given, kept when omitted.
  CreateViewState copyWith({
    CreateViewStep? step,
    bool? protect,
    bool? different,
    String? name,
    List<Fingerprint>? missing,
    bool? busy,
    ViewsFailure? Function()? failure,
    ViewSummary? Function()? created,
  }) => CreateViewState(
    protectedNow: protectedNow,
    step: step ?? this.step,
    protect: protect ?? this.protect,
    different: different ?? this.different,
    name: name ?? this.name,
    missing: missing ?? this.missing,
    busy: busy ?? this.busy,
    failure: failure == null ? this.failure : failure(),
    created: created == null ? this.created : created(),
  );

  @override
  String toString() =>
      'CreateViewState(step: $step, protectedNow: $protectedNow, '
      'protect: $protect, different: $different, name: $name, '
      'missing: $missing, busy: $busy, failure: $failure, '
      'created: ${created?.id})';
}
