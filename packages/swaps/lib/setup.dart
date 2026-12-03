export 'src/domain/swaps_view_scope.dart' show SwapsView, SwapsViewScope;

export 'src/data/db/boltz_swaps_database.dart' show BoltzSwapsDatabase;
export 'src/swaps.dart' show SwapSettlement;

/// Default endpoints supplied when composing the app's swap services.
abstract final class SwapServiceDefaults {
  static const boltzMainnetUrlPath = 'boltz.exchange/v2';
  static const boltzTestnetUrlPath = 'api.testnet.boltz.exchange/v2';
  static const String swapApiStagingUrl = 'https://staging.boltzbackup.com';
  static const String swapApiMainnetUrl = 'https://api.boltzbackup.com';
}
