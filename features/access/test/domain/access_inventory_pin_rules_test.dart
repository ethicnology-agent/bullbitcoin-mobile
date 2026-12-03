import 'package:access/src/domain/access_failure.dart';
import 'package:access/src/domain/access_inventory.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';

import '../support/inventory_fixture.dart';

/// The inventory's PIN rules reach the PIN screens as their own failures, so
/// the user reads why a PIN was not saved rather than a generic error.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  AccessFailure failureOf(Result<void, AccessFailure> result) =>
      switch (result) {
        Err(:final failure) => failure,
        Ok() => fail('expected a refusal'),
      };

  test('a new PIN shorter than six digits is refused as too short', () async {
    final fixture = await InventoryFixture.open();
    addTearDown(fixture.close);
    final access = AccessInventory(fixture.inventory);
    expect(
      failureOf(await access.setCredential('1234')),
      isA<AccessPinTooShortFailure>(),
    );
  });

  test('a weak new PIN is refused without saying why', () async {
    final fixture = await InventoryFixture.open(pin: '582039');
    addTearDown(fixture.close);
    expect(await fixture.inventory.unlock('582039'), isA<Ok>());
    final access = AccessInventory(fixture.inventory);
    expect(
      failureOf(await access.setCredential('123456')),
      isA<AccessPinRejectedFailure>(),
    );
  });

  test('a PIN proposed during a cooldown reports the wait', () async {
    final fixture = await InventoryFixture.open(pin: '582039');
    addTearDown(fixture.close);
    expect(await fixture.inventory.unlock('582039'), isA<Ok>());
    // Wrong entries inside the open session still count.
    for (var i = 0; i < 4; i++) {
      expect(await fixture.inventory.authenticate('000000'), isA<Ok>());
    }
    final access = AccessInventory(fixture.inventory);
    expect(
      failureOf(await access.setCredential('371958')),
      isA<AccessPinCooldownFailure>().having(
        (f) => f.seconds,
        'seconds',
        inInclusiveRange(1, 60),
      ),
    );
  });
}
