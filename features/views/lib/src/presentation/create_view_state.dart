import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewSummary;

import '../domain/entities/new_view_protection.dart';
import '../domain/views_failure.dart';

/// How a new view will open, from the choices of the creation screen. A
/// choice of the screen only: the command receives a [NewViewProtection].
///
/// Protection is all or none: while no view has a PIN, turning it on gives
/// every view one; once views have one, the new view inherits the PIN of the
/// view in use unless the user asks for a different one.
enum ViewPinPlan {
  /// No view has a PIN and the new one gets none.
  none,

  /// The first PIN, for every view including the new one.
  everyView,

  /// The first PIN for the existing views and another for the new one.
  split,

  /// The PIN of the view in use.
  inherit,

  /// A PIN of the new view's own, once views have one.
  own;

  factory ViewPinPlan.of({
    required bool protectedNow,
    required bool protect,
    required bool different,
  }) => switch ((protectedNow, protect, different)) {
    (false, false, _) => ViewPinPlan.none,
    (false, true, false) => ViewPinPlan.everyView,
    (false, true, true) => ViewPinPlan.split,
    (true, _, false) => ViewPinPlan.inherit,
    (true, _, true) => ViewPinPlan.own,
  };

  /// How many new PINs the user chooses, in order: the PIN of the existing
  /// views first when two are needed.
  int get newPins => switch (this) {
    ViewPinPlan.none || ViewPinPlan.inherit => 0,
    ViewPinPlan.everyView || ViewPinPlan.own => 1,
    ViewPinPlan.split => 2,
  };

  /// Whether this choice sets the first PIN, which protects every view.
  bool get protectsEveryView =>
      this == ViewPinPlan.everyView || this == ViewPinPlan.split;

  /// Whether the new view opens with a PIN no existing view uses.
  bool get separate => this == ViewPinPlan.split || this == ViewPinPlan.own;

  /// The protection for [pins], chosen in the order of [newPins]; null when
  /// they do not fit.
  NewViewProtection? protection(List<String> pins) => switch ((this, pins)) {
    (ViewPinPlan.none || ViewPinPlan.inherit, []) =>
      const NewViewProtection.inherit(),
    (ViewPinPlan.everyView, [final pin]) => NewViewProtection.everyView(pin),
    (ViewPinPlan.split, [final everyView, final own]) =>
      NewViewProtection.split(everyView: everyView, own: own),
    (ViewPinPlan.own, [final pin]) => NewViewProtection.own(pin),
    _ => null,
  };
}

/// Where the creation of a view stands.
enum CreateViewStep {
  /// Name and PIN choices.
  form,

  /// Seeds a new PIN would protect lack a tested backup.
  backup,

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
