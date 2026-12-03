import 'new_view_protection.dart';

/// Whom a new PIN chosen during a creation is for.
enum PinTarget {
  /// The views that exist now, the view in use included.
  existingViews,

  /// The new view alone.
  newView,
}

/// How a new view will open: the protection rules of a creation.
///
/// Protection is all or none: while no view has a PIN, turning it on gives
/// every view one, atomically with the creation; once views have one, the
/// new view inherits the PIN of the view in use unless the user asks for a
/// different one. The command receives the [NewViewProtection] built here.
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

  /// The new PINs the user chooses, in this order: the PIN of the existing
  /// views first when two are needed.
  List<PinTarget> get pinTargets => switch (this) {
    ViewPinPlan.none || ViewPinPlan.inherit => const [],
    ViewPinPlan.everyView => const [PinTarget.existingViews],
    ViewPinPlan.split => const [PinTarget.existingViews, PinTarget.newView],
    ViewPinPlan.own => const [PinTarget.newView],
  };

  int get newPins => pinTargets.length;

  /// Whether the new view opens behind a PIN, which needs tested backups.
  bool get protects => this != ViewPinPlan.none;

  /// Whether this choice sets the first PIN, which protects every view.
  bool get protectsEveryView =>
      this == ViewPinPlan.everyView || this == ViewPinPlan.split;

  /// Whether the new view opens with a PIN no existing view uses.
  bool get separate => this == ViewPinPlan.split || this == ViewPinPlan.own;

  /// The protection for [pins], chosen in the order of [pinTargets]; null
  /// when they do not fit.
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
