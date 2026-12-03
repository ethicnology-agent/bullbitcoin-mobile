import 'dart:async';

import 'package:primitives/primitives.dart';
import 'package:swaps/src/data/models/swap_network.dart';
import 'package:swaps/src/data/swap_storage.dart';
import 'package:swaps/src/domain/entities/swap.dart';
import 'package:swaps/src/domain/entities/swap_failure.dart';
import 'package:swaps/src/domain/swap_candidates.dart';
import 'package:swaps/src/domain/swap_store.dart';
import 'package:swaps/src/util.dart' show SwapsException;

/// The swaps of one environment, read from the engine's database.
///
/// A swap's identity is `(network, id)`. This reader covers both networks of
/// its environment and names them explicitly in every query, so a swap id
/// shared by Bitcoin and Liquid is never read from the wrong chain.
class SwapStoreImpl implements SwapStore, SwapCandidates {
  final SwapStorage _storage;
  final NetworkEnv _environment;

  factory SwapStoreImpl({
    required SwapStorage storage,
    required NetworkEnv environment,
  }) => SwapStoreImpl._(storage, environment);

  SwapStoreImpl._(this._storage, this._environment) {
    if (_environment == NetworkEnv.signet) {
      throw ArgumentError('Swap store namespace does not match its network');
    }
  }

  Set<Network> get _networks => {
    swapNetwork(_environment, isLiquid: false),
    swapNetwork(_environment, isLiquid: true),
  };

  Future<Result<T, SwapsFailure>> _read<T>(Future<T> Function() read) async {
    try {
      return Ok(await read());
    } catch (e) {
      if (e is Error) rethrow;
      return Err(classifySwapsFailure(e));
    }
  }

  Future<Swap?> _fetch(String swapId) async =>
      (await _storage.fetchUnique(_networks, swapId))?.toEntity();

  @override
  Future<Result<Swap, SwapsFailure>> get(String swapId) => _read(() async {
    final swap = await _fetch(swapId);
    if (swap == null) throw SwapsException('swap $swapId not stored');
    return swap;
  });

  @override
  Stream<Result<Swap, SwapsFailure>> watch(String swapId) => _storage
      .watchAny(_networks, swapId)
      .transform(
        StreamTransformer.fromHandlers(
          handleData: (model, sink) => sink.add(Ok(model.toEntity())),
          handleError: (error, stackTrace, sink) => error is Error
              ? sink.addError(error, stackTrace)
              : sink.add(Err(classifySwapsFailure(error))),
        ),
      );

  @override
  Future<Result<List<Swap>, SwapsFailure>> all({String? walletId}) =>
      _read(() async {
        final models = await _storage.fetchAll(
          walletId: walletId,
          networks: _networks,
        );
        return [for (final model in models) model.toEntity()];
      });

  @override
  Future<Result<Swap?, SwapsFailure>> byTxId(String txId) => _read(
    () async => (await _storage.fetchByTxId(
      networks: _networks,
      txId: txId,
    ))?.toEntity(),
  );

  @override
  Future<Result<List<Swap>, SwapsFailure>> ongoing({String? walletId}) =>
      _read(() async {
        final models = await _storage.fetchAll(networks: _networks);
        return [
          for (final model in models)
            if (model.toEntity() case final swap
                when _involves(swap, walletId) && _needsWatching(swap))
              swap,
        ];
      });

  @override
  Future<Result<List<Swap>, SwapsFailure>> candidatesById(String swapId) =>
      _read(() async {
        final candidates = <Swap>[];
        for (final network in _networks) {
          final model = await _storage.fetch(network, swapId);
          if (model != null) candidates.add(model.toEntity());
        }
        return candidates;
      });

  @override
  Future<Result<List<Swap>, SwapsFailure>> candidatesByTxId(String txId) =>
      _read(() async {
        final models = await _storage.fetchAll(networks: _networks);
        return [
          for (final model in models)
            if (model.toEntity() case final swap
                when swap.sendTxId == txId ||
                    swap.receiveTxId == txId ||
                    swap.refundTxId == txId)
              swap,
        ];
      });

  @override
  Future<Result<Set<(String, String)>, SwapsFailure>> storedIdentities() =>
      _read(() => _storage.fetchIdentities(_networks));

  @override
  Stream<void> changes(String swapId) => _storage.changesAny(_networks, swapId);

  bool _involves(Swap swap, String? walletId) =>
      walletId == null ||
      swap.walletId == walletId ||
      swap is ChainSwap && swap.receiveWalletId == walletId;

  bool _needsWatching(Swap swap) =>
      swap.status == SwapStatus.pending ||
      swap.status == SwapStatus.paid ||
      swap.hasPendingLockup ||
      swap.nextAction != SwapAction.none;
}
