import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/entities/sp_backend_config.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/usecases/check_sp_wallet_setup_usecase.dart';
import 'package:silent/src/domain/usecases/get_sp_active_network_usecase.dart';
import 'package:silent/src/domain/usecases/list_sp_account_seeds_usecase.dart';

import '../../sp_fakes.dart';

final class _Setup implements CheckSpWalletSetupUsecase {
  Result<bool, SilentFailure> answer = const Ok(true);

  @override
  Future<Result<bool, SilentFailure>> execute() async => answer;

  @override
  Future<Result<bool, SilentFailure>> read() async => answer;
}

final class _Network implements GetSpActiveNetworkUsecase {
  Result<BitcoinNetwork, SilentFailure> answer = const Ok(
    BitcoinNetwork.mainnet,
  );

  /// Answers each later read with this network, as a switch would.
  BitcoinNetwork? switchTo;
  int reads = 0;

  @override
  Future<Result<BitcoinNetwork, SilentFailure>> execute() async {
    reads++;
    final next = switchTo;
    if (reads > 1 && next != null) return Ok(next);
    return answer;
  }
}

/// Records the network the gate was asked about.
final class _RecordingGate extends FakeSpFeatureGateUsecase {
  final asked = <BitcoinNetwork?>[];

  @override
  Future<Result<bool, SilentFailure>> check({
    BitcoinNetwork? network,
    SpBackendConfig? config,
    bool allowUnconfigured = false,
  }) async {
    asked.add(network);
    return Ok(allowed);
  }
}

void main() {
  final seed = Fingerprint('a3f291c0');
  late _RecordingGate gate;
  late _Setup setup;
  late _Network network;
  late Result<Fingerprint?, Failure> defaultSeed;
  late List<BitcoinNetwork> looked;

  setUp(() {
    gate = _RecordingGate();
    setup = _Setup();
    network = _Network();
    defaultSeed = Ok(seed);
    looked = [];
  });

  Future<Result<List<Fingerprint>, SilentFailure>> run() =>
      ListSpAccountSeedsUsecase(
        gate: gate,
        setup: setup,
        network: network,
        readDefaultFingerprint: (network) async {
          looked.add(network);
          return defaultSeed;
        },
      ).execute();

  test('an admitted, set-up account names its default seed', () async {
    expect((await run() as Ok).value, [seed]);
  });

  test('a feature off, not set up, on another network or without a default '
      'seed names none', () async {
    gate.allowed = false;
    expect((await run() as Ok).value, isEmpty);
    gate.allowed = true;
    setup.answer = const Ok(false);
    expect((await run() as Ok).value, isEmpty);
    setup.answer = const Ok(true);
    network.answer = const Err(SilentUnsupportedNetwork());
    expect((await run() as Ok).value, isEmpty);
    network.answer = const Ok(BitcoinNetwork.mainnet);
    defaultSeed = const Ok(null);
    expect((await run() as Ok).value, isEmpty);
  });

  test('a read that fails is a failure, never an empty answer', () async {
    setup.answer = const Err(SilentUnexpected('read'));
    expect(await run(), isA<Err<List<Fingerprint>, SilentFailure>>());
    setup.answer = const Ok(true);
    defaultSeed = const Err(SilentUnexpected('read'));
    expect(await run(), isA<Err<List<Fingerprint>, SilentFailure>>());
  });

  test('one network read decides both the admission and the seed, so a '
      'switch in between cannot pair one network with another seed', () async {
    network.switchTo = BitcoinNetwork.testnet;
    await run();
    expect(network.reads, 1);
    expect(gate.asked, [BitcoinNetwork.mainnet]);
    expect(looked, [BitcoinNetwork.mainnet]);
  });

  test('listing leaves the redirect cache of the setup state alone', () async {
    final config = FakeSpBackendConfigRepository();
    await config.save(spBackendConfig(network: BitcoinNetwork.mainnet));
    expect(config.isSetUpNow, isFalse);
    final result = await ListSpAccountSeedsUsecase(
      gate: gate,
      setup: CheckSpWalletSetupUsecase(
        configRepository: config,
        files: FakeSpAccountRepository(),
      ),
      network: network,
      readDefaultFingerprint: (_) async => defaultSeed,
    ).execute();
    expect((result as Ok).value, [seed]);
    expect(config.isSetUpNow, isFalse);
  });
}
