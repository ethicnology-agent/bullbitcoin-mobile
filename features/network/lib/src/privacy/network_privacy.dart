import 'package:bull_logger/bull_logger.dart';
import 'package:bull_tor/tor.dart';
import 'package:electrum/electrum.dart';
import 'package:get_it/get_it.dart';
import 'package:mempool/mempool.dart';
import 'package:meta/meta.dart';
import 'package:preferences/preferences.dart';
import 'package:primitives/primitives.dart';

import '../electrum_settings/domain/add_electrum_server_usecase.dart';
import '../electrum_settings/domain/update_electrum_settings_usecase.dart';
import '../mempool_settings/domain/usecases/set_custom_mempool_server_usecase.dart';
import 'network_privacy_failure.dart';

/// Applies network privacy selections after app services are available.
final class NetworkPrivacy {
  final Preferences _preferences;
  final EmbeddedTor _tor;
  final ElectrumServers _electrum;
  final AddElectrumServerUsecase _addElectrum;
  final SetCustomMempoolServerUsecase _setMempool;

  NetworkPrivacy._(
    this._preferences,
    this._tor,
    this._electrum,
    Mempool mempool,
  ) : _addElectrum = AddElectrumServerUsecase(
        _electrum,
        UpdateElectrumSettingsUsecase(_electrum.options),
      ),
      _setMempool = SetCustomMempoolServerUsecase(mempool, _preferences);

  /// Persists the mode before applying it to embedded Tor.
  @useResult
  Future<Result<void, NetworkPrivacyFailure>> setTorTransport(
    TorTransportMode mode,
  ) => _apply(() async {
    // Unlike the interactive toggle, a staged selection must report a
    // failed write so the caller can retain it and retry.
    if (await _preferences.setTorTransportMode(mode) case Err()) {
      return const NetworkPrivacyTorFailure();
    }
    try {
      return switch (await _tor.setMode(mode)) {
        TorReady() => null,
        _ => const NetworkPrivacyTorFailure(),
      };
    } on TorBackendException {
      return const NetworkPrivacyTorFailure();
    }
  });

  /// Probes and adds a custom Bitcoin server for the active environment.
  @useResult
  Future<Result<void, NetworkPrivacyFailure>> addElectrumServer({
    required String url,
    required bool enableSsl,
  }) => _apply(() async {
    final Environment environment;
    switch (await _preferences.readActiveEnvironment()) {
      case Ok(:final value):
        environment = value;
      case Err():
        return const NetworkPrivacyUnexpectedFailure();
    }

    final ElectrumServerNetwork network;
    try {
      network = ElectrumServerNetwork.fromNetworkEnv(
        environment.networkEnv,
        isLiquid: false,
      );
    } on ElectrumUnsupportedNetworkException {
      return const NetworkPrivacyElectrumFailure();
    }

    final int? lastPriority;
    switch (await _electrum.fetch(network: network)) {
      case Ok(:final value):
        lastPriority = value
            .where((server) => server.isCustom)
            .lastOrNull
            ?.priority;
      case Err():
        return const NetworkPrivacyElectrumFailure();
    }
    final ElectrumOptions options;
    switch (await _electrum.options.fetch(network: network)) {
      case Ok(:final value):
        options = value;
      case Err():
        return const NetworkPrivacyElectrumFailure();
    }
    return switch (await _addElectrum.execute(
      url: url,
      enableSsl: enableSsl,
      network: network,
      lastPriority: lastPriority,
      currentOptions: () => options,
    )) {
      Ok() => null,
      Err() => const NetworkPrivacyElectrumFailure(),
    };
  });

  /// Probes and replaces the custom Bitcoin explorer for the active environment.
  @useResult
  Future<Result<void, NetworkPrivacyFailure>> setMempoolServer({
    required String url,
    required bool enableSsl,
  }) => _apply(() async {
    // The use case resolves this Bitcoin chain marker against Preferences,
    // rejecting environments with no public explorer before it probes.
    return switch (await _setMempool.execute(
      url,
      network: BitcoinNetwork.mainnet,
      enableSsl: enableSsl,
    )) {
      Ok() => null,
      Err() => const NetworkPrivacyMempoolFailure(),
    };
  });

  Future<Result<void, NetworkPrivacyFailure>> _apply(
    Future<NetworkPrivacyFailure?> Function() operation,
  ) async {
    final NetworkPrivacyFailure? failure;
    try {
      failure = await operation();
    } on Exception {
      return _failed(const NetworkPrivacyUnexpectedFailure());
    }
    return failure == null ? const Ok(null) : _failed(failure);
  }

  Result<void, NetworkPrivacyFailure> _failed(NetworkPrivacyFailure failure) {
    log.warning('Network privacy update failed: ${failure.runtimeType}');
    return Err(failure);
  }
}

void setupNetworkPrivacy(GetIt services, Preferences preferences) {
  services.registerLazySingleton<NetworkPrivacy>(
    () => NetworkPrivacy._(
      preferences,
      services<Tor>().embedded,
      services<Electrum>().servers,
      services<Mempool>(),
    ),
  );
}
