import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId, ViewSummary;

import 'entities/new_view_protection.dart';
import 'entities/view_selection.dart';
import 'entities/view_wallet.dart';
import 'views_failure.dart';

/// What the Mirage screens need of the views. The implementation answers for
/// the live session only, and knows nothing of a view the session did not
/// open. Every operation is listed under "Pending wiring" in the README with
/// what the inventory publishes for it today.
abstract interface class ViewsPort {
  /// The views the session opened, by name. Empty while locked.
  List<ViewSummary> get views;

  /// The view in use, or null while locked.
  ViewId? get active;

  /// Emits whenever the views, the view in use or the lock change.
  Stream<void> get changes;

  /// The wallets of the view in use. A failed read is a failure, never an
  /// empty list.
  Future<Result<List<ViewWallet>, ViewsFailure>> wallets();

  /// The seeds without a tested backup that a PIN would protect: among
  /// [secrets], or every seed of every view when [everyView], as the first
  /// PIN protects them all. Writes nothing and takes no PIN; the command
  /// that sets the PIN decides again when it writes.
  Future<Result<List<Fingerprint>, ViewsFailure>> unbacked({
    required Set<Fingerprint> secrets,
    required bool everyView,
  });

  Future<Result<void, ViewsFailure>> activate(ViewId id);

  /// Makes a view holding [selection], protected as [protection] says, in
  /// one step: on any failure nothing was written. Nothing keeps the PINs.
  Future<Result<ViewSummary, ViewsFailure>> create({
    required String name,
    required ViewSelection selection,
    required NewViewProtection protection,
  });

  /// Gives the opened, protected view [id] a PIN of its own. The proposal is
  /// counted like an unlock and refused neutrally; nothing keeps the PIN.
  Future<Result<void, ViewsFailure>> setPin(ViewId id, String pin);

  Future<Result<void, ViewsFailure>> rename(ViewId id, String name);

  /// Deletes an opened view other than the one in use. Its visible outcome
  /// never depends on whether another view, opened or not, holds its seeds
  /// or wallets: that only decides what is physically removed.
  Future<Result<void, ViewsFailure>> delete(ViewId id);

  /// Whether the view in use lets background sync read its descriptors.
  Future<Result<void, ViewsFailure>> setBackground(bool enabled);
}
