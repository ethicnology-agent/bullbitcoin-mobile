import 'package:swaps/swaps.dart';
import 'package:primitives/primitives.dart';
import 'package:transactions/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:secrets/secrets.dart' show WalletInventory;
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';

import 'dart:io';

/// The failure an [Err] carries, typed by the [Result]; an [Ok] fails the test.
F _failureOf<T, F extends Failure>(Result<T, F> result) => switch (result) {
  Ok() => fail('expected an Err, got Ok'),
  Err(:final failure) => failure,
};

/// The value an [Ok] carries; an [Err] fails the test, naming the failure.
T _valueOf<T, F extends Failure>(Result<T, F> result) => switch (result) {
  Ok(:final value) => value,
  Err(:final failure) => fail('expected an Ok, got ${failure.runtimeType}'),
};

class _MockGetSwapUsecase extends Mock implements GetSwapUsecase {}

class _MockWatchSwapUsecase extends Mock implements WatchSwapUsecase {}

class _MockInventory extends Mock implements WalletInventory {}

final class _StoresOn implements InstallationWideStores {
  const _StoresOn();

  @override
  Future<bool> off() async => false;

  @override
  Stream<bool> get changes => const Stream.empty();
}

final _shown = CheckSwapOpenedUsecase(_MockInventory(), const _StoresOn());

Swap _swap() => Swap.lnReceive(
  id: 'swap-1',
  keyIndex: 0,
  type: SwapType.lightningToBitcoin,
  status: SwapStatus.pending,
  environment: SwapEnvironment.mainnet,
  creationTime: DateTime.utc(2026),
  receiveWalletId: 'w1',
  invoice: 'lnbc1',
);

void main() {
  group('GetTransactionSwapUsecase', () {
    late _MockGetSwapUsecase getSwap;
    late GetTransactionSwapUsecase usecase;

    setUp(() {
      getSwap = _MockGetSwapUsecase();
      usecase = GetTransactionSwapUsecase(getSwap, _shown);
    });

    test('forwards the swap on success', () async {
      final swap = _swap();
      when(() => getSwap.execute(swapId: 'swap-1'))
          .thenAnswer((_) async => Ok(swap));

      expect(_valueOf(await usecase.execute('swap-1')), swap);
    });

    test('sanitizes a Boltz reason', () async {
      when(() => getSwap.execute(swapId: 'swap-1')).thenAnswer(
        (_) async => const Err(
          SwapsUnexpectedFailure('boltz: swap not found for preimage abc123'),
        ),
      );

      final result = await usecase.execute('swap-1');

      final failure = _failureOf(result);
      expect(failure, isA<TransactionSwapUnavailableFailure>());
      // A preimage is key material; a Boltz reason is developer detail.
      expect(failure.logMessage, isNot(contains('preimage')));
      expect(failure.logMessage, isNot(contains('boltz')));
    });
  });

  group('WatchTransactionSwapUsecase', () {
    late _MockWatchSwapUsecase watchSwap;
    late WatchTransactionSwapUsecase usecase;

    setUp(() {
      watchSwap = _MockWatchSwapUsecase();
      usecase = WatchTransactionSwapUsecase(watchSwap, _shown);
    });

    test('wraps each event in Ok', () async {
      final swap = _swap();
      when(() => watchSwap.execute('swap-1'))
          .thenAnswer((_) => Stream.value(swap));

      final emitted = await usecase.execute('swap-1').toList();

      expect(_valueOf(emitted.single), swap);
    });

    test('turns a stream error into a failure value, not a throw', () async {
      when(() => watchSwap.execute('swap-1')).thenAnswer(
        (_) => Stream.error(StateError('boltz websocket closed: 1006')),
      );

      final emitted = await usecase.execute('swap-1').toList();

      final failure = _failureOf(emitted.single);
      expect(failure, isA<TransactionSwapUnavailableFailure>());
      expect(failure.logMessage, isNot(contains('websocket')));
    });

    test('turns a throw on subscribe into a failure value', () async {
      when(() => watchSwap.execute('swap-1'))
          .thenThrow(SwapsException('no such swap'));

      final emitted = await usecase.execute('swap-1').toList();

      expect(
        _failureOf(emitted.single),
        isA<TransactionSwapUnavailableFailure>(),
      );
    });
  });

  group('a protected installation (R3)', () {
    late Directory directory;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('swap-details-r3-');
    });

    tearDown(() => directory.delete(recursive: true));

    test('the details of a swap outside the opened views are refused only in '
        'a build with multiple views', () async {
      final opened = await openInventoryForTesting(directory, protected: true);
      addTearDown(opened.close);
      final getSwap = _MockGetSwapUsecase();
      final watchSwap = _MockWatchSwapUsecase();
      final swap = _swap();
      when(() => getSwap.execute(swapId: 'swap-1'))
          .thenAnswer((_) async => Ok(swap));
      when(() => watchSwap.execute('swap-1'))
          .thenAnswer((_) => Stream.value(swap));
      final check = CheckSwapOpenedUsecase(
        opened.inventory,
        opened.inventory.installationWideStores,
      );

      final read = await GetTransactionSwapUsecase(
        getSwap,
        check,
      ).execute('swap-1');
      final watched = await WatchTransactionSwapUsecase(
        watchSwap,
        check,
      ).execute('swap-1').toList();

      if (multiViewSupported) {
        expect(_failureOf(read), isA<TransactionSwapUnavailableFailure>());
        expect(watched, hasLength(1));
        expect(
          _failureOf(watched.single),
          isA<TransactionSwapUnavailableFailure>(),
        );
      } else {
        expect(_valueOf(read), swap);
        expect(_valueOf(watched.single), swap);
      }
    });
  });
}
