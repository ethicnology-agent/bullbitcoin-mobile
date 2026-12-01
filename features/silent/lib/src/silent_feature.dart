import 'dart:async';

import 'package:bull_logger/bull_logger.dart';
import 'package:flutter/widgets.dart';
import 'package:get_it/get_it.dart';
import 'package:secrets/storage.dart'
    show InstallationWideStores, multiViewSupported;
import 'package:go_router/go_router.dart';
import 'package:preferences/preferences.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';
import 'package:silent/src/data/bwk_sp_account_repository.dart';
import 'package:silent/src/domain/usecases/get_sp_secret_usecase.dart';
import 'package:silent/src/presentation/sp_cubit.dart';
import 'package:silent/src/presentation/sp_settings_cubit.dart';
import 'package:silent/src/presentation/sp_setup_cubit.dart';
import 'package:silent/src/silent.dart';
import 'package:silent/src/silent_graph.dart';
import 'package:silent/src/ui/sp_router.dart';
import 'package:silent/src/watchers/sp_electrum_reconnect_watcher.dart';
import 'package:silent/src/watchers/sp_tip_watcher.dart';

typedef SilentRouteAccess = ({
  NetworkEnv? environment,
  bool isSuperuser,
  bool isDevModeEnabled,
});

final class SilentFeature {
  final GetIt _services;
  final String _walletHomePath;
  final SilentRouteAccess Function(BuildContext) _readRouteAccess;
  final List<RouteBase> routes;
  bool _foregroundWatchers = false;
  bool _suspended = false;
  bool _stopFailed = false;
  bool _restartWatchers = false;
  Future<void>? _suspending;
  StreamSubscription<bool>? _installationChanges;
  bool _installationOff = false;

  SilentFeature._(
    this._services,
    this._walletHomePath,
    this._readRouteAccess,
    this.routes,
  );

  @visibleForTesting
  SilentFeature.forTesting(
    GetIt services, {
    SilentRouteAccess Function(BuildContext)? readRouteAccess,
  }) : this._(
         services,
         '/',
         readRouteAccess ?? (_) => throw UnimplementedError(),
         const [],
       );

  static SilentFeature mount({
    required Preferences preferences,
    required Secrets secrets,
    required InstallationWideStores installation,
    required ReadSilentFingerprint readDefaultFingerprint,
    required SilentRouteAccess Function(BuildContext) readRouteAccess,
    required String walletHomePath,
    required void Function(BuildContext) openSend,
    required Widget Function(BuildContext, int) balanceBuilder,
    required Widget Function(BuildContext) settingsIconBuilder,
    bool startForegroundWatchers = false,
  }) {
    final services = GetIt.asNewInstance();
    services.registerSingleton(preferences);
    services.registerSingleton(secrets);
    services.registerSingleton<InstallationWideStores>(installation);
    SilentGraph.setup(services, readDefaultFingerprint: readDefaultFingerprint);
    final feature = SilentFeature._(
      services,
      walletHomePath,
      readRouteAccess,
      List.unmodifiable([
        SpSetupRouter.route(
          successRedirectPath: walletHomePath,
          createSetupCubit: services.get<SpSetupCubit>,
        ),
        SpRouter.route(
          createCubit: services.get<SpCubit>,
          createSettingsCubit: services.get<SpSettingsCubit>,
          openSend: openSend,
          exitRedirectPath: walletHomePath,
          balanceBuilder: balanceBuilder,
          settingsIconBuilder: settingsIconBuilder,
        ),
      ]),
    );
    feature.followInstallation(installation);
    if (startForegroundWatchers) feature.startForegroundWatchers();
    return feature;
  }

  @visibleForTesting
  bool get foregroundWatchersStarted => _foregroundWatchers;

  /// Follows the installation-wide stores (R3): when they are off, at mount
  /// or once [InstallationWideStores.changes] says so, the live scan session
  /// stops and neither [startForegroundWatchers] nor [resume] restarts it; the
  /// closed gate keeps the account from opening again. When they turn back
  /// on, the session resumes as after any suspension.
  @visibleForTesting
  void followInstallation(InstallationWideStores installation) {
    _installationChanges ??= installation.changes.listen(_onInstallation);
    unawaited(
      installation.off().then((off) {
        if (off) _onInstallation(true);
      }),
    );
  }

  void _onInstallation(bool off) {
    if (off == _installationOff) return;
    _installationOff = off;
    if (off) {
      unawaited(_stopForInstallation());
      return;
    }
    // No credential is left: the session may run again once its stop is
    // confirmed.
    final stopping = _suspending;
    if (stopping == null) {
      resume();
    } else {
      unawaited(stopping.then((_) => resume(), onError: (_) {}));
    }
  }

  /// The stop runs unawaited, so its failure is logged here rather than lost.
  Future<void> _stopForInstallation() async {
    try {
      await suspend();
    } on Object catch (error) {
      log.warning(
        'Silent session did not stop when the stores turned off',
        error: error.runtimeType,
      );
    }
  }

  void startForegroundWatchers() {
    if (_foregroundWatchers || _installationOff) return;
    SilentGraph.startForegroundWatchers(_services);
    _foregroundWatchers = true;
  }

  Silent get silent => _services<SilentCapability>();

  /// Leaves Silent Payments paths while the installation-wide stores are off
  /// (R3). A build with multiple views then reads the setup through the gate
  /// on each path, never from a cache; any other build keeps the synchronous
  /// view it always used.
  Future<String?> redirect(BuildContext context, String path) async {
    if (!isSpPath(path)) return null;
    final access = _readRouteAccess(context);
    if (await _services<InstallationWideStores>().off()) {
      return _walletHomePath;
    }
    final silent = _services<SilentCapability>();
    final setUp = multiViewSupported
        ? switch (await silent.isSetUp()) {
            Ok(:final value) => value,
            Err() => false,
          }
        : silent.isSetUpNow;
    return spRedirect(
      path,
      environment: access.environment,
      isSuperuser: access.isSuperuser,
      isDevModeEnabled: access.isDevModeEnabled,
      isSpWalletSetup: setUp,
      gateClosedRedirectPath: _walletHomePath,
    );
  }

  /// Revokes the signing account now: nothing new opens, then the foreground
  /// watchers and the native account stop. Completes once the account is
  /// confirmed closed; a stop that fails throws and the account stays closed.
  Future<void> suspend() {
    final stopping = _suspending;
    if (stopping != null) return stopping;
    if (_suspended) return Future<void>.value();
    _suspended = true;
    _restartWatchers = _foregroundWatchers;
    final account = _services<BwkSpAccountRepository>();
    account.beginTeardown();
    return _suspending = _stop(account);
  }

  Future<void> _stop(BwkSpAccountRepository account) async {
    try {
      if (_foregroundWatchers) {
        _foregroundWatchers = false;
        await Future.wait([
          _services<SpTipWatcher>().dispose(),
          _services<SpElectrumReconnectWatcher>().dispose(),
        ]);
      }
      final outcome = await account.dispose();
      if (outcome case Err(:final failure)) {
        throw StateError('Silent account did not stop: ${failure.runtimeType}');
      }
    } catch (_) {
      _stopFailed = true;
      rethrow;
    } finally {
      _suspending = null;
    }
  }

  /// Lets the account open again and restarts the watchers [suspend] stopped.
  /// Does nothing until the stop is confirmed, or after a failed stop.
  void resume() {
    if (!_suspended || _suspending != null || _stopFailed) return;
    if (_installationOff) return;
    _suspended = false;
    _services<BwkSpAccountRepository>().endTeardown();
    if (_restartWatchers) startForegroundWatchers();
  }

  Future<Result<void, SilentFailure>> close() async {
    await _installationChanges?.cancel();
    if (_foregroundWatchers) {
      await _services<SpTipWatcher>().dispose();
      await _services<SpElectrumReconnectWatcher>().dispose();
    }
    return _services<BwkSpAccountRepository>().close();
  }
}
