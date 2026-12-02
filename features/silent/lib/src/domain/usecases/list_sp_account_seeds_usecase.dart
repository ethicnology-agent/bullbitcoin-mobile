import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/usecases/check_sp_wallet_setup_usecase.dart';
import 'package:silent/src/domain/usecases/get_sp_active_network_usecase.dart';
import 'package:silent/src/domain/usecases/get_sp_feature_gate_usecase.dart';
import 'package:silent/src/domain/usecases/get_sp_secret_usecase.dart';

/// The seed the Silent Payments account derives from, when that account is
/// available here: the feature admitted on the active network, set up, and
/// its default seed known. Otherwise an empty list. Reads settings, the stored
/// configuration and the wallet inventory only; it opens no session.
class ListSpAccountSeedsUsecase {
  final GetSpFeatureGateUsecase _gate;
  final CheckSpWalletSetupUsecase _setup;
  final GetSpActiveNetworkUsecase _network;
  final ReadSilentFingerprint _readDefaultFingerprint;

  ListSpAccountSeedsUsecase({
    required this._gate,
    required this._setup,
    required this._network,
    required this._readDefaultFingerprint,
  });

  /// The active network is read once and decides both the admission and the
  /// seed lookup, so a network switch meanwhile cannot pair them wrongly. The
  /// setup state is read without refreshing the route redirects' cache.
  @useResult
  Future<Result<List<Fingerprint>, SilentFailure>> execute() async {
    final BitcoinNetwork network;
    switch (await _network.execute()) {
      case Err(failure: SilentUnsupportedNetwork()):
        return const Ok([]);
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        network = value;
    }
    switch (await _gate.check(network: network)) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: false):
        return const Ok([]);
      case Ok():
        break;
    }
    switch (await _setup.read()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: false):
        return const Ok([]);
      case Ok():
        break;
    }
    return switch (await _readDefaultFingerprint(network)) {
      Ok(value: final seed?) => Ok([seed]),
      Ok() => const Ok([]),
      Err() => const Err(SilentUnexpected('SP account seed read failed')),
    };
  }
}
