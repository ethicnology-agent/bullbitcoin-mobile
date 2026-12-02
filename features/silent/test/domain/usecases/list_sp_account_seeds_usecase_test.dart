import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/usecases/check_sp_wallet_setup_usecase.dart';
import 'package:silent/src/domain/usecases/get_sp_active_network_usecase.dart';
import 'package:silent/src/domain/usecases/list_sp_account_seeds_usecase.dart';

import '../../sp_fakes.dart';

final class _Setup implements CheckSpWalletSetupUsecase {
  Result<bool, SilentFailure> answer = const Ok(true);

  @override
  Future<Result<bool, SilentFailure>> execute() async => answer;
}

final class _Network implements GetSpActiveNetworkUsecase {
  Result<BitcoinNetwork, SilentFailure> answer = const Ok(
    BitcoinNetwork.mainnet,
  );

  @override
  Future<Result<BitcoinNetwork, SilentFailure>> execute() async => answer;
}

void main() {
  final seed = Fingerprint('a3f291c0');
  late FakeSpFeatureGateUsecase gate;
  late _Setup setup;
  late _Network network;
  late Result<Fingerprint?, Failure> defaultSeed;

  setUp(() {
    gate = FakeSpFeatureGateUsecase();
    setup = _Setup();
    network = _Network();
    defaultSeed = Ok(seed);
  });

  Future<Result<List<Fingerprint>, SilentFailure>> run() =>
      ListSpAccountSeedsUsecase(
        gate: gate,
        setup: setup,
        network: network,
        readDefaultFingerprint: (_) async => defaultSeed,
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
}
