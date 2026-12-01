import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId, ViewSummary;

import 'entities/view_pin_plan.dart';
import 'entities/view_selection.dart';
import 'entities/view_wallet.dart';
import 'views_failure.dart';

/// What the screens need of the views. The implementation answers for the live
/// session only, and knows nothing of a view the session did not open.
abstract interface class ViewsPort {
  /// The views the session opened, by name. Empty while locked.
  List<ViewSummary> get views;

  /// The view in use, or null while locked.
  ViewId? get active;

  /// Emits whenever the views, the view in use or the lock change.
  Stream<void> get changes;

  /// The wallets of the view in use.
  Future<Result<List<ViewWallet>, ViewsFailure>> wallets();

  Future<Result<void, ViewsFailure>> activate(ViewId id);

  /// Makes a view holding [selection], protected as [plan] says with the new
  /// [pins] in its order, in one step. [currentPin] proves the PIN of the
  /// view in use when [plan] asks for it. Nothing keeps the PINs.
  Future<Result<ViewSummary, ViewsFailure>> create(
    String name, {
    required ViewSelection selection,
    required ViewPinPlan plan,
    List<String> pins = const [],
    String? currentPin,
  });

  /// The seeds a new view holding [secrets] would have to prove, with a new
  /// PIN or not. Writes nothing and takes no PIN.
  Future<Result<List<Fingerprint>, ViewsFailure>> unbackedFor(
    Set<Fingerprint> secrets, {
    required bool withPin,
  });

  /// Gives the opened view [id] a different PIN, proving [currentPin], the
  /// PIN of the view in use, first.
  Future<Result<void, ViewsFailure>> setPin(
    ViewId id, {
    required String pin,
    required String currentPin,
  });

  Future<Result<void, ViewsFailure>> rename(ViewId id, String name);

  Future<Result<void, ViewsFailure>> delete(ViewId id);

  /// Whether the view in use lets background sync read its descriptors.
  Future<Result<void, ViewsFailure>> setBackground(bool enabled);
}
