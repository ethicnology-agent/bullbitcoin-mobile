import 'dart:convert';

import 'package:bip39_mnemonic/bip39_mnemonic.dart' as bip39;
import 'package:convert/convert.dart' as convert;
import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:recoverbull/recoverbull.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/src/crypto/derivers/derivers.dart' show Deriver;

import 'fake_secure_storage_platform.dart';
import 'result_helpers.dart';
import 'support/open_inventory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SecretsInventory inventory;
  late SessionAuthority authority;
  late Set<String> registered;
  setUp(() async {
    final directory = await vaultTestDirectory('vault-passkey-');
    final opened = await openFreshInventory(directory);
    inventory = opened.inventory;
    authority = opened.authority;
    registered = {};
    addTearDown(() async {
      await inventory.close();
      await opened.admission.close();
      await directory.delete(recursive: true);
    });
  });

  Future<void> register(String fingerprint) async {
    if (registered.add(fingerprint)) {
      valueOf(
        await inventory.registerProvedWalletForTesting(
          localWallet(fingerprint, fingerprint),
        ),
      );
    }
  }

  final generatedWrongKey = VaultKey(convert.hex.encode(generateRandomBytes()));
  // Generate the wallet fixture at runtime; no mnemonic is persisted in source.
  final words = bip39.Mnemonic.generate(
    bip39.Language.english,
    length: bip39.MnemonicLength.words12,
  ).words;

  String fingerprintFor(String passphrase) {
    final seed = Deriver.fingerprint.seed(
      words,
      language: bip39.Language.english,
      passphrase: passphrase,
    );
    try {
      return Deriver.fingerprint.fingerprint(seed).hex;
    } finally {
      seed.fillRange(0, seed.length, 0);
    }
  }

  final plainFingerprint = fingerprintFor('');
  final passphraseFingerprint = fingerprintFor('TREZOR');

  final backupId = List<int>.generate(32, (i) => i + 1);
  const rpId = 'passkey-demo.ethicnology.com';
  final credentialId = List<int>.generate(16, (i) => 0x40 + i);

  String entryWith(String? passphrase) => jsonEncode({
    'mnemonicWords': words,
    'passphrase': passphrase,
    'runtimeType': 'mnemonic',
  });

  final mnemonicEntry = entryWith(null);

  Secrets secretsWith(FakeSecureStoragePlatform storage) {
    storage.install();
    return Secrets(authority: authority, scratchDirectory: () async => '.');
  }

  Future<Secret> secretIn(Secrets secrets) async {
    await register(plainFingerprint);
    return ok(await secrets.fetch(Fingerprint(plainFingerprint)));
  }

  Future<Secret> protectedSecretIn(Secrets secrets) async {
    await register(passphraseFingerprint);
    return ok(await secrets.fetch(Fingerprint(passphraseFingerprint)));
  }

  Future<Result<({EncryptedVault vault, VaultKey key}), SecretFailure>>
  sealPasskey(Secret secret, {Map<String, dynamic> metadata = const {}}) async {
    await register(secret.id.hex);
    return inventory.createRecoverbullPasskeyBackup(
      secret: secret,
      backupId: backupId,
      rpId: rpId,
      credentialId: credentialId,
      metadata: metadata,
    );
  }

  /// A version 2 file built with the package's public format API and the
  /// ordinary BIP85 vault key that sealed [v1File].
  String passkeyFileFor(String v1File, String keyHex) {
    final path = (jsonDecode(v1File) as Map<String, dynamic>)['path'] as String;
    return RecoverBull.createPasskeyBackup(
      backupId: backupId,
      rpId: rpId,
      credentialId: credentialId,
      secret: utf8.encode(
        jsonEncode({'mnemonic': words, 'mnemonicLanguage': 'english'}),
      ),
      backupKey: convert.hex.decode(keyHex),
      path: path,
    ).toJson();
  }

  group('sealing a passkey vault', () {
    late Secrets secrets;

    setUp(() {
      secrets = secretsWith(
        FakeSecureStoragePlatform(
          entries: {'seed_$plainFingerprint': mnemonicEntry},
        ),
      );
    });

    test('writes version 2 with the supplied backup id and passkey', () async {
      final vault = ok(await sealPasskey(await secretIn(secrets)));

      final file = jsonDecode(vault.vault.json) as Map<String, dynamic>;
      expect(file['version'], 2);
      expect(file['id'], convert.hex.encode(backupId));
      expect(file.containsKey('salt'), isFalse);
      expect(file.containsKey('prf_salt'), isFalse);
      expect(file['path'], startsWith("1608'/0'/"));
      expect(file['passkey'], {
        'rp_id': rpId,
        'credential_id': encodeCredentialId(credentialId),
      });
    });

    test('carries the caller metadata and never the words', () async {
      final vault = ok(
        await sealPasskey(
          (await secretIn(secrets)),
          metadata: const {'isEncryptedVaultTested': true},
        ),
      );

      final file = jsonDecode(vault.vault.json) as Map<String, dynamic>;
      final values = jsonEncode(file.values.toList());
      expect(vault.vault.json, isNot(contains(jsonEncode(words))));
      for (final word in {...words}) {
        expect(values, isNot(contains(jsonEncode(word))));
      }
      expect(vault.toString(), isNot(contains(vault.key.hex)));
      expect(vault.key.toString(), isNot(contains(vault.key.hex)));
    });

    test('the caller cannot overwrite the mnemonic field', () async {
      final secret = await secretIn(secrets);
      await expectLater(
        sealPasskey(
          secret,
          metadata: const {
            'mnemonic': <String>['attacker'],
          },
        ),
        throwsArgumentError,
      );
    });

    test(
      'the key is the ordinary BIP85 key, verified without storage',
      () async {
        final vault = ok(await sealPasskey(await secretIn(secrets)));
        final storage = FakeSecureStoragePlatform();
        final target = secretsWith(storage);

        expect(
          ok(
            await target.recoverbull.fingerprint(
              vault: vault.vault,
              key: vault.key,
            ),
          ),
          Fingerprint(plainFingerprint),
        );
        expect(storage.entries, isEmpty);
      },
    );

    test(
      'a passphrase-protected wallet keeps its passphrase-derived key',
      () async {
        final source = secretsWith(
          FakeSecureStoragePlatform(
            entries: {'seed_$passphraseFingerprint': entryWith('TREZOR')},
          ),
        );
        final secret = await protectedSecretIn(source);
        final vault = ok(await sealPasskey(secret));
        final target = secretsWith(FakeSecureStoragePlatform());

        expect(
          err(
            await target.recoverbull.fingerprint(
              vault: vault.vault,
              key: vault.key,
            ),
          ),
          isA<VaultIdentityMismatchFailure>(),
        );
        expect(
          ok(
            await target.recoverbull.fingerprint(
              vault: vault.vault,
              key: vault.key,
              passphrase: 'TREZOR',
            ),
          ).hex,
          passphraseFingerprint,
        );
      },
    );
  });

  group('a passkey vault keeps the BIP85 passphrase check', () {
    test(
      'without the passphrase it reports a vault identity mismatch',
      () async {
        final source = secretsWith(
          FakeSecureStoragePlatform(
            entries: {'seed_$passphraseFingerprint': entryWith('TREZOR')},
          ),
        );
        final secret = await protectedSecretIn(source);
        await register(secret.id.hex);
        final vault = ok(
          await inventory.createRecoverbullBackup(secret: secret),
        );
        final file = passkeyFileFor(vault.vault.json, vault.key.hex);

        final storage = FakeSecureStoragePlatform();
        final result = await secretsWith(storage).recoverbull.restore(
          vault: EncryptedVault(json: file),
          key: vault.key,
        );

        expect(err(result), isA<VaultIdentityMismatchFailure>());
        expect(storage.entries, isEmpty);
      },
    );

    test('a wrong passphrase is the same mismatch', () async {
      final source = secretsWith(
        FakeSecureStoragePlatform(
          entries: {'seed_$passphraseFingerprint': entryWith('TREZOR')},
        ),
      );
      final vault = ok(await sealPasskey(await protectedSecretIn(source)));
      final storage = FakeSecureStoragePlatform();

      final result = await secretsWith(storage).recoverbull
          .restore(vault: vault.vault, key: vault.key, passphrase: 'incorrect');

      expect(err(result), isA<VaultIdentityMismatchFailure>());
      expect(storage.entries, isEmpty);
    });

    test('the correct passphrase restores the wallet', () async {
      final source = secretsWith(
        FakeSecureStoragePlatform(
          entries: {'seed_$passphraseFingerprint': entryWith('TREZOR')},
        ),
      );
      final vault = ok(await sealPasskey(await protectedSecretIn(source)));
      final storage = FakeSecureStoragePlatform();

      final restored = ok(
        await secretsWith(storage).recoverbull
            .restore(vault: vault.vault, key: vault.key, passphrase: 'TREZOR'),
      );

      expect(restored.secret.id.hex, passphraseFingerprint);
      expect(storage.entries.keys, ['seed_$passphraseFingerprint']);
    });

    test('an unverified empty-passphrase sibling stays opt-in', () async {
      final source = secretsWith(
        FakeSecureStoragePlatform(
          entries: {'seed_$passphraseFingerprint': entryWith('TREZOR')},
        ),
      );
      final vault = ok(await sealPasskey(await protectedSecretIn(source)));

      final sibling = ok(
        await secretsWith(FakeSecureStoragePlatform()).recoverbull
            .restore(vault: vault.vault, key: vault.key, allowUnverified: true),
      );

      expect(sibling.secret.id.hex, plainFingerprint);
    });

    test(
      'a wallet without a passphrase restores without a false mismatch',
      () async {
        final source = secretsWith(
          FakeSecureStoragePlatform(
            entries: {'seed_$plainFingerprint': mnemonicEntry},
          ),
        );
        final vault = ok(
          await sealPasskey(
            (await secretIn(source)),
            metadata: const {'isEncryptedVaultTested': true},
          ),
        );
        final storage = FakeSecureStoragePlatform();

        final restored = ok(
          await secretsWith(storage).recoverbull
              .restore(vault: vault.vault, key: vault.key),
        );

        expect(restored.secret.id.hex, plainFingerprint);
        expect(restored.metadata, {'isEncryptedVaultTested': true});
        expect(restored.metadata.containsKey('mnemonic'), isFalse);
      },
    );
  });

  group('a passkey vault binds its identifying bytes', () {
    late Secrets secrets;

    setUp(() {
      secrets = secretsWith(
        FakeSecureStoragePlatform(
          entries: {'seed_$plainFingerprint': mnemonicEntry},
        ),
      );
    });

    test('changing the backup id no longer opens the file', () async {
      final vault = ok(await sealPasskey(await secretIn(secrets)));
      final file = jsonDecode(vault.vault.json) as Map<String, dynamic>
        ..['id'] = 'ff' * 32;
      final storage = FakeSecureStoragePlatform();

      final result = await secretsWith(storage).recoverbull.restore(
        vault: EncryptedVault(json: jsonEncode(file)),
        key: vault.key,
      );

      expect(err(result), isA<InvalidVaultFailure>());
      expect(storage.entries, isEmpty);
    });

    test('a wrong key fails rather than restoring garbage', () async {
      final vault = ok(await sealPasskey(await secretIn(secrets)));
      final storage = FakeSecureStoragePlatform();

      final result = await secretsWith(storage).recoverbull
          .restore(vault: vault.vault, key: generatedWrongKey);

      expect(err(result), isA<InvalidVaultFailure>());
      expect(storage.entries, isEmpty);
    });

    test('a tampered ciphertext fails before storing anything', () async {
      final vault = ok(await sealPasskey(await secretIn(secrets)));
      final file = jsonDecode(vault.vault.json) as Map<String, dynamic>;
      final envelope = base64.decode(file['ciphertext'] as String);
      envelope[envelope.length - 1] ^= 0x01;
      file['ciphertext'] = base64.encode(envelope);
      final storage = FakeSecureStoragePlatform();

      final result = await secretsWith(storage).recoverbull.restore(
        vault: EncryptedVault(json: jsonEncode(file)),
        key: vault.key,
      );

      expect(err(result), isA<InvalidVaultFailure>());
      expect(storage.entries, isEmpty);
    });
  });
}
