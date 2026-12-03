import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId, ViewSummary;

import '../domain/entities/wallet_unit.dart';
import '../domain/views_failure.dart';

/// What the Mirage screens show. Immutable; it holds no PIN.
final class ViewsState {
  final List<ViewSummary> views;
  final ViewId? active;

  /// The wallets of the view in use, grouped into selectable units; null
  /// until read, and while the read fails.
  final List<WalletUnit>? units;

  /// The seeds of the view in use without a tested backup.
  final Set<Fingerprint> unbacked;

  /// Why the wallets or their backups could not be read, shown as such:
  /// a failed read is never an empty list.
  final ViewsFailure? readFailure;
  final bool busy;

  /// The last refusal of a command, if any.
  final ViewsFailure? failure;

  const ViewsState({
    this.views = const [],
    this.active,
    this.units,
    this.unbacked = const {},
    this.readFailure,
    this.busy = false,
    this.failure,
  });

  ViewSummary? get activeView =>
      views.where((view) => view.id == active).firstOrNull;

  ViewSummary? view(ViewId id) =>
      views.where((view) => view.id == id).firstOrNull;

  /// The nullable fields are replaced when given, kept when omitted; pass
  /// `() => null` to clear one.
  ViewsState copyWith({
    List<ViewSummary>? views,
    ViewId? Function()? active,
    List<WalletUnit>? Function()? units,
    Set<Fingerprint>? unbacked,
    ViewsFailure? Function()? readFailure,
    bool? busy,
    ViewsFailure? Function()? failure,
  }) => ViewsState(
    views: views ?? this.views,
    active: active == null ? this.active : active(),
    units: units == null ? this.units : units(),
    unbacked: unbacked ?? this.unbacked,
    readFailure: readFailure == null ? this.readFailure : readFailure(),
    busy: busy ?? this.busy,
    failure: failure == null ? this.failure : failure(),
  );

  @override
  String toString() =>
      'ViewsState(views: ${views.map((view) => view.id).toList()}, '
      'active: $active, units: ${units?.map((unit) => unit.key).toList()}, '
      'unbacked: $unbacked, readFailure: $readFailure, busy: $busy, '
      'failure: $failure)';
}
