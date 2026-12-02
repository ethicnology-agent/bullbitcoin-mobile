import 'dart:io' show Platform, sleep;

import 'package:flutter_test/flutter_test.dart';
import 'package:secrets/storage.dart';

void main() {
  test('the system boot clock reads a growing time since boot', () {
    const clock = SystemBootClock();
    final first = clock.now();
    if (!(Platform.isLinux || Platform.isMacOS)) {
      markTestSkipped('only a Linux or macOS host runs this test');
      return;
    }
    expect(first, isNotNull);
    expect(first, greaterThan(Duration.zero));
    sleep(const Duration(milliseconds: 20));
    final second = clock.now();
    expect(second, isNotNull);
    expect(
      (second ?? Duration.zero) - (first ?? Duration.zero),
      greaterThanOrEqualTo(const Duration(milliseconds: 20)),
    );
  });

  test('the system boot clock names the boot it reads', () {
    if (!(Platform.isLinux || Platform.isMacOS)) {
      markTestSkipped('only a Linux or macOS host runs this test');
      return;
    }
    const clock = SystemBootClock();
    final id = clock.bootId();
    expect(id, isNotNull);
    expect(id, isNotEmpty);
    expect(clock.bootId(), id, reason: 'one boot, one identifier');
  });
}
