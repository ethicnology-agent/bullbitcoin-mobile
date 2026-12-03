import 'dart:async';

import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

import '../util.dart' show SwapAmbiguousIdentityException, SwapsException;
import 'entities/swap.dart';
import 'entities/swap_failure.dart';
import 'swap_candidates.dart';
import 'swap_store.dart';
import 'swaps_view_scope.dart';

/// Decides, for one operation over one captured view, which swaps it may
/// see: a swap is shown only when the view holds every wallet it moves funds
/// between. An unknown or empty wallet id is not held, so the swap is hidden;
/// hiding never deletes anything.
final class SwapViewFilter {
  final SwapsView _view;
  final Map<String, bool> _held = {};

  SwapViewFilter._(this._view);

  @useResult
  static Future<Result<SwapViewFilter, SwapsFailure>> open(
    SwapsViewScope scope,
  ) async => (await scope.current()).map(SwapViewFilter._);

  String get viewId => _view.id;

  bool get isCurrent => _view.isCurrent;

  @useResult
  Future<Result<bool, SwapsFailure>> holds(String walletId) async {
    if (!isCurrent) {
      return const Err(SwapsStorageFailure('Wallet view changed'));
    }
    if (walletId.isEmpty) return const Ok(false);
    if (_held[walletId] case final known?) return Ok(known);
    final answer = await _view.holdsWallet(walletId);
    if (answer case Ok(:final value)) _held[walletId] = value;
    return answer;
  }

  @useResult
  Future<Result<bool, SwapsFailure>> shows(Swap swap) async {
    for (final walletId in swap.walletIds) {
      switch (await holds(walletId)) {
        case Ok(value: true):
          continue;
        case final hiddenOrFailed:
          return hiddenOrFailed;
      }
    }
    return const Ok(true);
  }

  @useResult
  Future<Result<List<Swap>, SwapsFailure>> visible(Iterable<Swap> swaps) async {
    final shown = <Swap>[];
    for (final swap in swaps) {
      switch (await shows(swap)) {
        case Ok(value: true):
          shown.add(swap);
        case Ok():
          break;
        case Err(:final failure):
          return Err(failure);
      }
    }
    return isCurrent
        ? Ok(shown)
        : const Err(SwapsStorageFailure('Wallet view changed'));
  }
}

/// The swaps the open wallet view may see: the authorized read every
/// foreground consumer uses. A hidden swap reads exactly as one that is not
/// stored, and lookups by id or transaction decide ambiguity only among the
/// swaps the view may see, so a hidden duplicate never fails them. A failure
/// to read the view is a failure, never an empty result. The engine's watcher
/// reads the unscoped store, so every swap keeps being claimed or refunded
/// whichever view is open.
final class ViewScopedSwapStore implements SwapStore {
  final SwapStore _store;
  final SwapCandidates _candidates;
  final SwapsViewScope _scope;

  const ViewScopedSwapStore(this._store, this._candidates, this._scope);

  @override
  Future<Result<Swap, SwapsFailure>> get(String swapId) async =>
      switch (await _inView(
        (view) => _unique(view, () => _candidates.candidatesById(swapId)),
      )) {
        Ok(value: final swap?) => Ok(swap),
        Ok() => Err(_notStored(swapId)),
        Err(:final failure) => Err(failure),
      };

  @override
  Stream<Result<Swap, SwapsFailure>> watch(String swapId) {
    final opened = SwapViewFilter.open(_scope);
    return _candidates
        .changes(swapId)
        .map<Result<void, SwapsFailure>>((_) => const Ok(null))
        // A failed change signal is a modeled failure here, at the boundary;
        // only a programmer error stays a stream error.
        .transform(
          StreamTransformer<
            Result<void, SwapsFailure>,
            Result<void, SwapsFailure>
          >.fromHandlers(
            handleError: (error, stackTrace, sink) => error is Error
                ? sink.addError(error, stackTrace)
                : sink.add(Err(classifySwapsFailure(error))),
          ),
        )
        .asyncMap(
          (signal) async => switch (signal) {
            Ok() => await _withView(
              opened,
              // Each update rechecks wallet membership in the captured view.
              (view) => _unique(
                SwapViewFilter._(view._view),
                () => _candidates.candidatesById(swapId),
              ),
            ),
            Err(:final failure) => Err<Swap?, SwapsFailure>(failure),
          },
        )
        .expand<Result<Swap, SwapsFailure>>(
          (read) => switch (read) {
            Ok(value: final swap?) => [Ok(swap)],
            Ok() => const [],
            Err(:final failure) => [Err(failure)],
          },
        )
        // A change to a hidden row, or one signal per chain holding the id,
        // must not show: the open view sees an update only when its swap does
        // change.
        .distinct(
          (previous, next) => switch ((previous, next)) {
            (Ok(value: final before), Ok(value: final after)) =>
              before == after,
            _ => false,
          },
        );
  }

  @override
  Future<Result<List<Swap>, SwapsFailure>> all({String? walletId}) =>
      _inView((view) => _visible(view, () => _store.all(walletId: walletId)));

  @override
  Future<Result<Swap?, SwapsFailure>> byTxId(String txId) => _inView(
    (view) => _unique(view, () => _candidates.candidatesByTxId(txId)),
  );

  @override
  Future<Result<List<Swap>, SwapsFailure>> ongoing({String? walletId}) =>
      _inView(
        (view) => _visible(view, () => _store.ongoing(walletId: walletId)),
      );

  Future<Result<T, SwapsFailure>> _inView<T>(
    Future<Result<T, SwapsFailure>> Function(SwapViewFilter) read,
  ) => _withView(SwapViewFilter.open(_scope), read);

  Future<Result<T, SwapsFailure>> _withView<T>(
    Future<Result<SwapViewFilter, SwapsFailure>> opened,
    Future<Result<T, SwapsFailure>> Function(SwapViewFilter) read,
  ) async => switch (await opened) {
    Ok(value: final view) when view.isCurrent => await read(view),
    Ok() => const Err(SwapsStorageFailure('Wallet view changed')),
    Err(:final failure) => Err(failure),
  };

  /// The single candidate the view may see, null when it sees none.
  Future<Result<Swap?, SwapsFailure>> _unique(
    SwapViewFilter view,
    Future<Result<List<Swap>, SwapsFailure>> Function() read,
  ) async => switch (await _visible(view, read)) {
    Ok(value: []) => const Ok(null),
    Ok(value: [final swap]) => Ok(swap),
    Ok() => Err(classifySwapsFailure(const SwapAmbiguousIdentityException())),
    Err(:final failure) => Err(failure),
  };

  Future<Result<List<Swap>, SwapsFailure>> _visible(
    SwapViewFilter view,
    Future<Result<List<Swap>, SwapsFailure>> Function() read,
  ) async => switch (await read()) {
    Ok(:final value) => await view.visible(value),
    Err(:final failure) => Err(failure),
  };

  /// The failure the unscoped store gives for an id it does not hold.
  static SwapsFailure _notStored(String swapId) =>
      classifySwapsFailure(SwapsException('swap $swapId not stored'));
}
