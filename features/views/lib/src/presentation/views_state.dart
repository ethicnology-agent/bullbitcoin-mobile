import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId, ViewSummary;

import '../domain/entities/wallet_unit.dart';
import '../domain/views_failure.dart';

/// What the Mirage screens show. Immutable; [failure] is the last refusal, if
/// any. It holds no PIN.
final class ViewsState {
  final List<ViewSummary> views;
  final ViewId? active;

  /// The wallets of the view in use, grouped into selectable units.
  final List<WalletUnit> units;

  /// The seeds of the view in use without a tested backup.
  final Set<Fingerprint> unbacked;
  final bool busy;
  final ViewsFailure? failure;

  const ViewsState({
    this.views = const [],
    this.active,
    this.units = const [],
    this.unbacked = const {},
    this.busy = false,
    this.failure,
  });

  ViewSummary? get activeView =>
      views.where((view) => view.id == active).firstOrNull;

  ViewSummary? view(ViewId id) =>
      views.where((view) => view.id == id).firstOrNull;

  /// [active] and [failure] are replaced when given, kept when omitted; pass
  /// `() => null` to clear them.
  ViewsState copyWith({
    List<ViewSummary>? views,
    ViewId? Function()? active,
    List<WalletUnit>? units,
    Set<Fingerprint>? unbacked,
    bool? busy,
    ViewsFailure? Function()? failure,
  }) => ViewsState(
    views: views ?? this.views,
    active: active == null ? this.active : active(),
    units: units ?? this.units,
    unbacked: unbacked ?? this.unbacked,
    busy: busy ?? this.busy,
    failure: failure == null ? this.failure : failure(),
  );

  @override
  String toString() =>
      'ViewsState(views: ${views.map((view) => view.id).toList()}, '
      'active: $active, units: ${units.map((unit) => unit.key).toList()}, '
      'unbacked: $unbacked, busy: $busy, failure: $failure)';
}
