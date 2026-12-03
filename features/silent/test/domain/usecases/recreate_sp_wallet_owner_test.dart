import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart' show Secret;
import 'package:silent/src/domain/silent_failure.dart';
import 'package:silent/src/domain/sp_session_guard.dart';
import 'package:silent/src/domain/usecases/ensure_sp_session_usecase.dart';
import 'package:silent/src/domain/usecases/recreate_sp_wallet_usecase.dart';

import '../../sp_fakes.dart';

class _Session extends Mock implements EnsureSpSessionUsecase {}

/// The default seed of the view is [defaultSeed]; records every owner the
/// account is opened from.
class _Secrets extends MockGetSpSecretUsecase {
  final Fingerprint defaultSeed;
  final owners = <Fingerprint>[];

  _Secrets(this.defaultSeed);

  @override
  Future<Result<Fingerprint, SilentFailure>> defaultOwner(
    BitcoinNetwork network,
  ) async => Ok(defaultSeed);

  @override
  Future<Result<Secret, SilentFailure>> forOwner(
    Fingerprint owner,
    BitcoinNetwork network,
  ) {
    owners.add(owner);
    return super.forOwner(owner, network);
  }
}

void main() {
  final ownerA = Fingerprint('0badc0de');
  final defaultB = Fingerprint('0decade0');
  late FakeSpAccountRepository account;
  late FakeSpBackendConfigRepository configs;
  late _Secrets secrets;

  RecreateSpWalletUsecase build({required Set<Fingerprint> held}) =>
      RecreateSpWalletUsecase(
        getSpFeatureGateUsecase: FakeSpFeatureGateUsecase(),
        getSpSecretUsecase: secrets,
        repository: account,
        files: account,
        configRepository: configs,
        instances: resolveSpInstances(
          configs,
          view: FakeSilentViewScope(seeds: held, legacy: false),
        ),
        ensureSpSessionUsecase: _Session(),
        guard: SpSessionGuard(),
      );

  Future<Result<void, SilentFailure>> recreate(RecreateSpWalletUsecase u) =>
      u.execute(
        network: BitcoinNetwork.testnet,
        blindbitUrl: 'https://blindbit.example',
        electrumUrl: 'ssl://electrum.example:50002',
      );

  setUpAll(() => registerFallbackValue(BitcoinNetwork.testnet));

  setUp(() async {
    account = FakeSpAccountRepository(networkValue: BitcoinNetwork.testnet);
    configs = FakeSpBackendConfigRepository();
    await configs.saveOwned(
      spBackendConfig(network: BitcoinNetwork.testnet),
      ownerA,
    );
    secrets = _Secrets(defaultB);
    final secret = await spSecret();
    when(() => secrets.execute(any())).thenAnswer((_) async => Ok(secret));
  });

  test('rebuilds from the owner seed, not the view default', () async {
    final result = await recreate(build(held: {ownerA, defaultB}));

    expect(result, isA<Ok<void, SilentFailure>>());
    expect(secrets.owners, [ownerA]);
    expect(configs.owner, ownerA);
    expect(account.createCount, 1);
  });

  test('a view without the owner seed rebuilds nothing', () async {
    final result = await recreate(build(held: {defaultB}));

    expect((result as Err).failure, isA<SilentUnexpected>());
    expect(secrets.owners, isEmpty);
    expect(account.createCount, 0);
    expect(configs.owner, ownerA);
  });
}
