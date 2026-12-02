import 'package:ark/ark.dart' show ArkAccountId;
import 'package:bb_mobile/views_linked_accounts.dart';
import 'package:bull_ark/bull_ark.dart'
    show ArkAccountsFacade, ArkFailure, ArkFeatureStorageFailure;
import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:silent/silent.dart';
import 'package:views/setup.dart' show LinkedAccount, LinkedAccountKind;

final _seed = Fingerprint('a3f291c0');
final _other = Fingerprint('7be044d1');

/// Silent Payments as its published capability answers the reader; every
/// other member is outside this test.
final class _Silent implements Silent {
  bool enabled = true;
  bool setUp = true;
  BitcoinNetwork? net = BitcoinNetwork.mainnet;

  @override
  Future<Result<bool, SilentFailure>> isFeatureEnabled() async => Ok(enabled);

  @override
  Future<Result<bool, SilentFailure>> isSetUp() async => Ok(setUp);

  @override
  Future<Result<BitcoinNetwork?, SilentFailure>> network() async => Ok(net);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ArkAccountsFacade _ark(Result<List<ArkAccountId>, ArkFailure>? answer) =>
    ArkAccountsFacade(
      (network) async => answer ?? const Err(ArkFeatureStorageFailure()),
    );

ArkAccountId _account(Fingerprint parent, String server) => ArkAccountId(
  parent: parent,
  network: BitcoinNetwork.regtest,
  serverIdentity: server,
);

Future<List<(Fingerprint, LinkedAccountKind)>> _read({
  Silent? silent,
  ArkAccountsFacade? ark,
  BitcoinNetwork? network = BitcoinNetwork.regtest,
  Fingerprint? silentSeed,
}) async => [
  for (final account in await readViewLinkedAccounts(
    silent: silent,
    readSilentSeed: (_) async => Ok(silentSeed ?? _seed),
    ark: ark,
    readNetwork: () async => network,
  ))
    (account.parent, account.kind),
];

void main() {
  test('Silent Payments set up lists its seed', () async {
    expect(await _read(silent: _Silent()), [
      (_seed, LinkedAccountKind.silentPayments),
    ]);
  });

  test('Silent Payments off, not set up, or without a network lists '
      'nothing', () async {
    expect(await _read(silent: _Silent()..enabled = false), isEmpty);
    expect(await _read(silent: _Silent()..setUp = false), isEmpty);
    expect(await _read(silent: _Silent()..net = null), isEmpty);
    expect(await _read(), isEmpty);
  });

  test('Ark lists each parent once, on a network that supports it', () async {
    final ark = _ark(
      Ok([_account(_seed, 'a'), _account(_seed, 'b'), _account(_other, 'c')]),
    );
    expect(await _read(ark: ark), [
      (_seed, LinkedAccountKind.ark),
      (_other, LinkedAccountKind.ark),
    ]);
  });

  test(
    'Ark lists nothing off its networks, unmounted, or unreadable',
    () async {
      final ark = _ark(Ok([_account(_seed, 'a')]));
      expect(await _read(ark: ark, network: BitcoinNetwork.mainnet), isEmpty);
      expect(await _read(ark: ark, network: null), isEmpty);
      expect(await _read(ark: null), isEmpty);
      expect(await _read(ark: _ark(null)), isEmpty);
    },
  );

  test('both kinds together', () async {
    final accounts = await readViewLinkedAccounts(
      silent: _Silent()..net = BitcoinNetwork.regtest,
      readSilentSeed: (_) async => Ok(_seed),
      ark: _ark(Ok([_account(_other, 'a')])),
      readNetwork: () async => BitcoinNetwork.regtest,
    );
    expect(accounts.map((LinkedAccount a) => a.kind), [
      LinkedAccountKind.silentPayments,
      LinkedAccountKind.ark,
    ]);
  });
}
