import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/src/crypto/access_verifier.dart';
import 'package:secrets/storage.dart';

import 'support/view_fixture.dart';

/// Every verifier derived for a PIN is zeroed once used, including when the
/// write that would store it fails.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ViewFixture fixture;
  late SecretsInventory inventory;

  setUp(() async {
    fixture = await ViewFixture.create();
    inventory = ok(
      await SecretsInventory.open(
        file: fixture.file,
        admission: fixture.admission,
        authority: SessionAuthority(),
      ),
    );
  });

  tearDown(() async {
    AccessVerifier.derived = null;
    await inventory.close();
    await fixture.close();
  });

  Future<void> failCredentialWrites() => fixture.sql([
    'CREATE TRIGGER refuse_insert BEFORE INSERT ON credentials '
        "BEGIN SELECT RAISE(ABORT, 'refused'); END",
    'CREATE TRIGGER refuse_update BEFORE UPDATE ON credentials '
        "BEGIN SELECT RAISE(ABORT, 'refused'); END",
  ]);

  void expectAllZeroed(List<Uint8List> buffers) {
    expect(buffers, isNotEmpty);
    for (final buffer in buffers) {
      expect(buffer.every((byte) => byte == 0), isTrue);
    }
  }

  test('a first PIN whose write fails leaves no verifier behind', () async {
    await failCredentialWrites();
    final derived = AccessVerifier.derived = [];
    expect(await inventory.setCredential('582039'), isA<Err>());
    expectAllZeroed(derived);
  });

  test('a proposal whose write fails leaves no verifier behind', () async {
    ok(await inventory.setCredential('582039'));
    await failCredentialWrites();
    final derived = AccessVerifier.derived = [];
    expect(await inventory.setCredential('371958'), isA<Err>());
    expectAllZeroed(derived);
  });
}
