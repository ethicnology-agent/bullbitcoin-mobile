import 'dart:io';

import 'package:bull_payjoin/bull_payjoin.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';
import 'package:transactions/src/data/payjoin_setup.dart';

class _MockLifecycle extends Mock implements PayjoinLifecycle {}

class _MockSender extends Mock implements PayjoinSender {}

class _MockReceiver extends Mock implements PayjoinReceiver {}

class _MockSessions extends Mock implements PayjoinSessions {}

class _MockPolicy extends Mock implements PayjoinPolicyAccess {}

class _MockDiagnostics extends Mock implements PayjoinDiagnostics {}

void main() {
  late Directory directory;
  late _MockLifecycle lifecycle;
  late _MockPolicy policy;
  late _MockSender sender;

  setUpAll(
    () => registerFallbackValue(
      StartPayjoinSender(
        walletId: 'fallback',
        network: BitcoinNetwork.mainnet,
        bip21Uri: 'bitcoin:fallback',
        unsignedOriginalPsbt: 'unused',
        amount: Sats.fromInt(1),
        feeRate: FeeRate(1),
      ),
    ),
  );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('payjoin-r3-');
    lifecycle = _MockLifecycle();
    policy = _MockPolicy();
    sender = _MockSender();
    when(() => sender.start(any())).thenAnswer(
      (_) async => const Err(PayjoinProtocolRejectedFailure('stub')),
    );
    when(() => lifecycle.payjoin).thenReturn(
      Payjoin(
        sender: sender,
        receiver: _MockReceiver(),
        sessions: _MockSessions(),
        policy: policy,
        diagnostics: _MockDiagnostics(),
      ),
    );
    when(() => lifecycle.resume())
        .thenAnswer((_) async => const Ok<void, PayjoinFailure>(null));
    when(() => lifecycle.dispose()).thenAnswer((_) async {});
    when(() => policy.load())
        .thenAnswer((_) async => Ok(PayjoinPolicy.defaults()));
  });

  tearDown(() => directory.delete(recursive: true));

  Future<RecoverablePayjoin> runtimeFor({required bool protected}) async {
    final opened = await openInventoryForTesting(
      directory,
      protected: protected,
    );
    addTearDown(opened.close);
    final runtime = RecoverablePayjoin(
      () async => Ok(lifecycle),
      isCurrent: payjoinCurrent(
        opened.inventory.installationWideStores,
        () async => true,
      ),
    );
    addTearDown(runtime.dispose);
    return runtime;
  }

  test('a PIN refuses every Payjoin role and the session recovery only in a '
      'build with multiple views (R3)', () async {
    final runtime = await runtimeFor(protected: true);

    final sent = await runtime.payjoin.sender.start(
      StartPayjoinSender(
        walletId: 'wallet',
        network: BitcoinNetwork.mainnet,
        bip21Uri: 'bitcoin:fixture',
        unsignedOriginalPsbt: 'unused',
        amount: Sats.fromInt(10000),
        feeRate: FeeRate(1),
      ),
    );
    final loaded = await runtime.payjoin.policy.load();
    final resumed = await runtime.resume();

    if (multiViewSupported) {
      expect(
        (sent as Err<PayjoinSenderSession, PayjoinFailure>).failure,
        isA<PayjoinUnavailableFailure>(),
      );
      expect(loaded, isA<Err<PayjoinPolicy, PayjoinFailure>>());
      expect(resumed, isA<Err<void, PayjoinFailure>>());
      verifyZeroInteractions(lifecycle.payjoin.sender);
      verifyZeroInteractions(policy);
      verifyNever(() => lifecycle.resume());
    } else {
      expect(loaded, isA<Ok<PayjoinPolicy, PayjoinFailure>>());
      expect(resumed, isA<Ok<void, PayjoinFailure>>());
      verify(() => policy.load()).called(1);
      verify(() => sender.start(any())).called(1);
    }
  });

  test('without a PIN Payjoin stays available in every build', () async {
    final runtime = await runtimeFor(protected: false);

    expect(
      await runtime.payjoin.policy.load(),
      isA<Ok<PayjoinPolicy, PayjoinFailure>>(),
    );
    expect(await runtime.resume(), isA<Ok<void, PayjoinFailure>>());
  });
}
