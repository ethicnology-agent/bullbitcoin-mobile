/// How a new view will open, from the choices of the creation screen.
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

  /// Whether the command must first prove the PIN of the view in use.
  bool get asksCurrentPin => this == ViewPinPlan.own;

  /// How many new PINs the user chooses, in order: the PIN of the existing
  /// views first when two are needed.
  int get newPins => switch (this) {
    ViewPinPlan.none || ViewPinPlan.inherit => 0,
    ViewPinPlan.everyView || ViewPinPlan.own => 1,
    ViewPinPlan.split => 2,
  };

  /// Whether a new PIN is set, for the backup preflight.
  bool get setsPin => newPins > 0;

  /// Whether the new view opens with a PIN no existing view uses.
  bool get separate => this == ViewPinPlan.split || this == ViewPinPlan.own;
}
