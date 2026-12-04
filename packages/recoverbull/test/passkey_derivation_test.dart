import 'dart:typed_data';

import 'package:hex/hex.dart';
import 'package:pointycastle/digests/sha256.dart';
import 'package:recoverbull/recoverbull.dart';
import 'package:test/test.dart';

String sha256(List<int> bytes) =>
    HEX.encode(SHA256Digest().process(Uint8List.fromList(bytes)));

void main() {
  // Independent known-answer vector reviewed with Python hashlib/hmac and by
  // Astra: backup id, credential, PRF output, PRF salt, PRK, auth and
  // encryption keys.
  final backupId = HEX.decode(
    '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f',
  );
  final credentialId = HEX.decode('202122232425262728292a2b2c2d2e2f');
  // Public vector input: 32 sequential bytes, generated in memory.
  final prfOutput = List<int>.generate(32, (i) => i + 64);
  const rpId = 'passkey-demo.ethicnology.com';

  const expectedPrfSalt =
      '63a8542a5e7594969f262f03ab60f1a9c69765e41da001c3b9cc5d8682a28b43';
  const expectedAuthenticationKeySha256 =
      'e1e9e8ce8703ddf2bde09ba9cf9401ab34898ba9b5e5441eeedecde9cb813fea';
  const expectedEncryptionKeySha256 =
      'df882e10c13af917eebe2e25208fd2de0b2fef8ff49f3ac7c234de299ffbfa47';

  BackupKeys derive({
    List<int>? prf,
    String? rp,
    List<int>? credential,
    List<int>? id,
  }) {
    return PasskeyDerivation.deriveKeys(
      prfOutput: prf ?? prfOutput,
      rpId: rp ?? rpId,
      credentialId: credential ?? credentialId,
      backupId: id ?? backupId,
    );
  }

  group('PRF salt', () {
    test('matches the independent known-answer vector', () {
      expect(
        HEX.encode(PasskeyDerivation.prfSalt(backupId: backupId)),
        expectedPrfSalt,
      );
    });

    test('is 32 bytes and changes with the backup id', () {
      final salt = PasskeyDerivation.prfSalt(backupId: backupId);
      expect(salt.length, 32);

      final other = List<int>.filled(32, 0xaa);
      expect(salt, isNot(other));
      expect(
        PasskeyDerivation.prfSalt(backupId: other),
        isNot(PasskeyDerivation.prfSalt(backupId: backupId)),
      );
    });

    test('rejects a backup id that is not exactly 32 bytes', () {
      for (final length in [0, 31, 33]) {
        expect(
          () =>
              PasskeyDerivation.prfSalt(backupId: List<int>.filled(length, 0)),
          throwsA(isA<RecoverBullException>()),
          reason: '$length bytes',
        );
      }
    });
  });

  group('HKDF keys', () {
    test('match the independent known-answer vector', () {
      final keys = derive();
      expect(sha256(keys.authenticationKey), expectedAuthenticationKeySha256);
      expect(sha256(keys.encryptionKey), expectedEncryptionKeySha256);
    });

    test('authentication and encryption use separate labels', () {
      final keys = derive();
      expect(keys.authenticationKey, isNot(keys.encryptionKey));
    });

    test('each call returns fresh, mutable, caller-owned bytes', () {
      final originalPrf = List<int>.from(prfOutput);
      final first = derive();
      final second = derive();

      expect(prfOutput, originalPrf);
      expect(first.authenticationKey, second.authenticationKey);
      expect(first.encryptionKey, second.encryptionKey);
      expect(
        identical(first.authenticationKey, second.authenticationKey),
        false,
      );
      expect(identical(first.encryptionKey, second.encryptionKey), false);

      first.authenticationKey.fillRange(0, 32, 0);
      first.encryptionKey.fillRange(0, 32, 0);
      expect(sha256(second.authenticationKey), expectedAuthenticationKeySha256);
      expect(sha256(second.encryptionKey), expectedEncryptionKeySha256);
    });

    test('RP, credential and backup id are independently bound', () {
      final keys = derive();

      final otherRp = derive(rp: 'other.example.com');
      expect(otherRp.authenticationKey, isNot(keys.authenticationKey));
      expect(otherRp.encryptionKey, isNot(keys.encryptionKey));

      final otherCredential = derive(credential: List<int>.filled(16, 0x33));
      expect(otherCredential.authenticationKey, isNot(keys.authenticationKey));
      expect(otherCredential.encryptionKey, isNot(keys.encryptionKey));

      final otherId = derive(id: List<int>.filled(32, 0x44));
      expect(otherId.authenticationKey, isNot(keys.authenticationKey));
      expect(otherId.encryptionKey, isNot(keys.encryptionKey));
    });

    test('the RP is canonicalized before it is bound', () {
      final canonical = derive();
      final uppercase = derive(rp: 'PASSKEY-DEMO.ETHICNOLOGY.COM');
      expect(uppercase.authenticationKey, canonical.authenticationKey);
      expect(uppercase.encryptionKey, canonical.encryptionKey);
    });

    test('rejects PRF output that is not exactly 32 bytes', () {
      for (final length in [0, 31, 33]) {
        expect(
          () => derive(prf: List<int>.filled(length, 0)),
          throwsA(isA<RecoverBullException>()),
          reason: '$length bytes',
        );
      }
    });

    test('rejects a backup id that is not exactly 32 bytes', () {
      for (final length in [0, 31, 33]) {
        expect(
          () => derive(id: List<int>.filled(length, 0)),
          throwsA(isA<RecoverBullException>()),
          reason: '$length bytes',
        );
      }
    });

    test('accepts credential ids at both byte-length boundaries', () {
      final shortest = derive(credential: [0x01]);
      final longest = derive(credential: List<int>.filled(1023, 0x01));
      expect(shortest.authenticationKey.length, 32);
      expect(longest.authenticationKey.length, 32);
    });

    test('rejects credential ids outside the WebAuthn bounds', () {
      for (final length in [0, 1024]) {
        expect(
          () => derive(credential: List<int>.filled(length, 0x01)),
          throwsA(isA<RecoverBullException>()),
          reason: '$length bytes',
        );
      }
    });

    test('rejects a non-canonical relying-party id', () {
      expect(
        () => derive(rp: 'https://passkey-demo.ethicnology.com'),
        throwsA(isA<RecoverBullException>()),
      );
    });
  });
}
