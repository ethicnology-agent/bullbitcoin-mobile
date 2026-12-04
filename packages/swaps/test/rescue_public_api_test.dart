import 'dart:io';

import 'package:test/test.dart';

/// Rule 1, from a consumer's point of view: everything a consumer can reach
/// through the package's published libraries — those files and every file
/// they re-export, transitively — names no provider `restore` or engine
/// `rescue`. Consumers see the provider's swaps only through the view-scoped
/// `SwapRestore` and `SwapRescue` commands of `Swaps`.
void main() {
  test('no published library reaches the unscoped restore or rescue', () {
    final reachable = <String>{};

    void walk(String path) {
      if (!reachable.add(path)) return;
      final source = File(path).readAsStringSync();
      for (final match in RegExp(
        r"^export\s+'([^']+)'",
        multiLine: true,
      ).allMatches(source)) {
        final uri = match.group(1) ?? '';
        if (uri.startsWith('package:swaps/')) {
          walk('lib/${uri.substring('package:swaps/'.length)}');
        } else if (!uri.startsWith('package:') && !uri.startsWith('dart:')) {
          walk(File(path).parent.uri.resolve(uri).toFilePath());
        }
      }
    }

    for (final library in ['swaps', 'setup', 'testing', 'order_swaps']) {
      walk('lib/$library.dart');
    }

    final offending = [
      for (final path in reachable)
        if (RegExp(r'\b(rescue|restore)\s*\(')
            .hasMatch(File(path).readAsStringSync()))
          path,
    ];
    expect(reachable, contains('lib/src/swaps.dart'));
    expect(
      reachable,
      isNot(contains('lib/src/data/boltz_swap_repository.dart')),
    );
    expect(offending, isEmpty);
  });
}
