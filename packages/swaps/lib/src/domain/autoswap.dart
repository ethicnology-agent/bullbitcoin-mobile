import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

import '../log.dart';
import 'entities/auto_swap.dart';
import 'entities/swap_failure.dart';
import 'entities/swap_route.dart';

typedef ReadAutoSwapSettings =
    Future<Result<AutoSwap, AutoswapFailure>> Function(LiquidNetwork network);
typedef _RunProvider = Future<Result<String, AutoswapFailure>> Function(
  AutoswapRun run, {
  required LiquidNetwork network,
});

const autoswapSessionChanged = AutoswapExecutionFailure(
  'Autoswap session changed',
);

/// Settings and wallet identities captured in a single foreground session.
final class AutoswapRun {
  final AutoSwap settings;
  final String sourceWalletId;
  final bool Function() isCurrent;

  const AutoswapRun({
    required this.settings,
    required this.sourceWalletId,
    required this.isCurrent,
  });
}

/// Decides whether to start an automatic swap and which provider may run it.
///
/// The host supplies wallet and payment operations and serializes execution
/// (the foreground watcher permits one run at a time).
/// Only [AutoswapBoltzUnavailableFailure] from the Boltz callback permits
/// fallback, and it must mean the creation request itself failed with no
/// answer or a 5xx. An amount out of bounds, an unconfirmed creation or an
/// exception never permits fallback.
abstract interface class Autoswap {
  static Autoswap open({
    required ReadAutoSwapSettings readSettings,
    required bool Function()? Function() captureSession,
    required Future<Result<String, AutoswapFailure>> Function(LiquidNetwork)
    readSourceWallet,
    required Future<SwapRoute> Function() resolveRoute,
    required Future<Result<String, AutoswapFailure>> Function(
      AutoswapRun run, {
      required LiquidNetwork network,
    })
    runBoltz,
    required Future<Result<String, AutoswapFailure>> Function(
      AutoswapRun run, {
      required LiquidNetwork network,
    })
    runExchange,
  }) => _Autoswap(
    readSettings,
    captureSession,
    readSourceWallet,
    resolveRoute,
    runBoltz,
    runExchange,
  );

  /// Runs for [network], the Liquid network whose wallet just synced. Settings
  /// of another network are never read, and an autoswap never moves funds on
  /// a wallet that is not on [network].
  @useResult
  Future<Result<String, AutoswapFailure>> execute({
    required LiquidNetwork network,
  });
}

final class _Autoswap implements Autoswap {
  final ReadAutoSwapSettings _readSettings;
  final bool Function()? Function() _captureSession;
  final Future<Result<String, AutoswapFailure>> Function(LiquidNetwork)
  _readSourceWallet;
  final Future<SwapRoute> Function() _resolveRoute;
  final _RunProvider _runBoltz;
  final _RunProvider _runExchange;

  const _Autoswap(
    this._readSettings,
    this._captureSession,
    this._readSourceWallet,
    this._resolveRoute,
    this._runBoltz,
    this._runExchange,
  );

  @override
  @useResult
  Future<Result<String, AutoswapFailure>> execute({
    required LiquidNetwork network,
  }) async {
    try {
      return await _execute(network);
    } on Exception catch (error) {
      // A thrown provider exception does not establish that no write happened.
      return Err(AutoswapExecutionFailure(error.runtimeType.toString()));
    }
  }

  Future<Result<String, AutoswapFailure>> _execute(
    LiquidNetwork network,
  ) async {
    final isCurrent = _captureSession();
    if (isCurrent == null) return const Err(autoswapSessionChanged);
    final AutoSwap settings;
    switch (await _readSettings(network)) {
      case Ok(:final value):
        settings = value;
      case Err(:final failure):
        return Err(failure);
    }
    if (!isCurrent()) return const Err(autoswapSessionChanged);
    if (!settings.enabled || settings.showWarning) {
      return const Err(AutoswapDisabledFailure());
    }
    if (settings.violation case final violation?) {
      return Err(AutoswapInvalidSettingsFailure(violation));
    }
    final String sourceWalletId;
    switch (await _readSourceWallet(network)) {
      case Ok(:final value):
        sourceWalletId = value;
      case Err(:final failure):
        return Err(failure);
    }
    if (!isCurrent()) return const Err(autoswapSessionChanged);
    final run = AutoswapRun(
      settings: settings,
      sourceWalletId: sourceWalletId,
      isCurrent: isCurrent,
    );
    final route = await _resolveRoute();
    if (!isCurrent()) return const Err(autoswapSessionChanged);
    if (!route.startsWithBoltz) {
      return _runExchange(run, network: network);
    }
    final result = await _runBoltz(run, network: network);
    if (result case Err(failure: AutoswapBoltzUnavailableFailure())
        when route == SwapRoute.boltzWithExchangeFallback) {
      if (!isCurrent()) return const Err(autoswapSessionChanged);
      swapsLog.fine(
        '[Autoswap] Boltz cannot take the transfer, using the exchange',
      );
      return _runExchange(run, network: network);
    }
    return result;
  }
}
