import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:pointycastle/key_derivators/api.dart';
import 'package:pointycastle/key_derivators/argon2.dart';

abstract final class AccessVerifier {
  static const scheme = 'argon2id-v19';
  // OWASP Password Storage Cheat Sheet minimum for Argon2id: 19 MiB, two
  // passes, one lane. Every unlock runs several at once, one per isolate.
  static const params = 'm=19456,t=2,p=1';
  static const _memory = 19456;
  static const _iterations = 2;
  static const _lanes = 1;
  static const _saltLength = 16;
  static const _verifierLength = 32;

  static Uint8List newSalt() {
    final random = Random.secure();
    return Uint8List.fromList(
      List.generate(_saltLength, (_) => random.nextInt(256)),
    );
  }

  /// How many derivations ran, so tests can check that two paths cost the
  /// same work.
  @visibleForTesting
  static int derivations = 0;

  /// Derives [candidate] once per salt, concurrently, each in its own isolate.
  static Future<List<Uint8List>> deriveAll(
    String candidate,
    List<Uint8List> salts,
  ) => Future.wait([for (final salt in salts) derive(candidate, salt)]);

  /// Every buffer derived while set, so tests can check that each one is
  /// zeroed once used. Null outside tests.
  @visibleForTesting
  static List<Uint8List>? derived;

  static Future<Uint8List> derive(String candidate, Uint8List salt) async {
    derivations++;
    final output = await Isolate.run(() => _derive(candidate, salt));
    derived?.add(output);
    return output;
  }

  static bool supports({
    required String storedScheme,
    required String storedParams,
    required Uint8List salt,
    required Uint8List verifier,
  }) =>
      storedScheme == scheme &&
      storedParams == params &&
      salt.length == _saltLength &&
      verifier.length == _verifierLength;

  static bool equals(Uint8List derived, Uint8List expected) {
    var mismatch = 0;
    for (var i = 0; i < _verifierLength; i++) {
      mismatch |= derived[i] ^ expected[i];
    }
    return mismatch == 0;
  }

  static Uint8List _derive(String candidate, Uint8List salt) {
    final input = utf8.encode(candidate);
    try {
      final generator = Argon2BytesGenerator()
        ..init(
          Argon2Parameters(
            Argon2Parameters.ARGON2_id,
            salt,
            desiredKeyLength: _verifierLength,
            memory: _memory,
            iterations: _iterations,
            lanes: _lanes,
          ),
        );
      return generator.process(input);
    } finally {
      input.fillRange(0, input.length, 0);
    }
  }
}
