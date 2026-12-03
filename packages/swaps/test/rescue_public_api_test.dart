import 'dart:io';

import 'package:test/test.dart';

/// Rule 1: consumers rescue only through the view-scoped `SwapRescue`
/// command of `Swaps`; the engine's rescue, which takes the caller's wallet
/// authorization, is never part of the published API.
void main() {
  test('the published resolver has no rescue', () {
    final resolver = File('lib/src/domain/swap_resolver.dart')
        .readAsStringSync();

    expect(resolver, isNot(contains('rescue(')));
  });

  test('no published library exports the engine rescue', () {
    for (final library in ['swaps', 'setup', 'testing', 'order_swaps']) {
      final source = File('lib/$library.dart').readAsStringSync();
      expect(source, isNot(contains('swap_rescuer.dart')), reason: library);
      expect(
        source,
        isNot(contains('rescue_swap_usecase.dart')),
        reason: library,
      );
    }
  });
}
