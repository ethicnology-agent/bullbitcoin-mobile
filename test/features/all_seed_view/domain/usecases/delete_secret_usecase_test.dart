import 'dart:io';

import 'package:all_seed_view/testing.dart';
import 'package:bull_logger/bull_logger.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/custody.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart'
    show BackupProof, InventoryBackupVerification, RegisteredWallet;
import 'package:secrets/testing.dart';

import '../../../../support/inventory_fixture.dart';

class _MockSeedOwner extends Mock implements SeedReferencePort {}

/// The backup proofs the release judges. A seed is missing unless this test
/// states it is verified.
final class _Proofs implements InventoryBackupVerification {
  final Set<Fingerprint> verified = {};
  bool unreadable = false;

  @override
  Future<Result<BackupProof, SecretFailure>> verify(
    Fingerprint secret, {
    String? replacingWallet,
  }) async => unreadable
      ? const Err(BackupStateUnavailableFailure())
      : Ok(
          verified.contains(secret)
              ? BackupProof.verified
              : BackupProof.missing,
        );
}

/// Nothing outside the inventory depends on the seed.
final class _NoDependencies implements CustodyDependencies {
  const _NoDependencies();

  @override
  Future<CustodyHold> wallet(String walletId, NetworkEnv network) async =>
      CustodyHold.none;

  @override
  Future<CustodyHold> seed(Fingerprint seed) async => CustodyHold.none;
}

/// Deleting a seed from the all-seed screen lets the view in use go of it.
/// Refusals come only from what this view can see; the words go once nothing
/// holds them, which the entry surviving in the keystore asserts.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const words = [
    'abandon', 'abandon', 'abandon', 'abandon', 'abandon', 'abandon', //
    'abandon', 'abandon', 'abandon', 'abandon', 'abandon', 'about',
  ];

  late Directory directory;
  late FakeSecureStoragePlatform storage;
  late Secrets secrets;
  late _Proofs proofs;
  late InventoryFixture inventory;
  late SeedReferences references;
  late DeleteSecretUsecase usecase;
  late Fingerprint id;

  Iterable<String> storedSecrets() =>
      storage.entries.keys.where((k) => k.startsWith('seed_'));

  Future<List<String>> messages() async => [
    for (final row in await log.readLogs()) row.split('\t')[2],
  ];

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('seed-release-');
    log = Logger.replace(directory: directory);
    storage = FakeSecureStoragePlatform()..install();
    final authority = unlockedSessionAuthority();
    secrets = Secrets(
      authority: authority,
      scratchDirectory: () async => directory.path,
    );
    // Stored before the inventory starts, so its first view holds it.
    id = ((await secrets.import(
      words: words,
      language: Language.english,
    )) as Ok<Secret, SecretFailure>).value.id;
    proofs = _Proofs()..verified.add(id);
    inventory = await InventoryFixture.open(
      directory,
      backupVerification: proofs,
      authority: authority,
    );
    references = SeedReferences.forInventory(
      inventory.inventory,
      admission: SqliteParentCustodyAdmission(
        directory: () async => directory.path,
        mayCreate: true,
      ),
      backupVerification: proofs,
      dependencies: const _NoDependencies(),
    );
    usecase = DeleteSecretUsecase(secrets: secrets, seedReferences: references);
  });

  tearDown(() async {
    await inventory.close();
    await log.flush();
    await directory.delete(recursive: true);
  });

  RegisteredWallet wallet(String signer) => RegisteredWallet(
    id: 'wpkh([${id.hex}/84h/0h/0h])',
    secretFingerprint: signer == 'local' ? id.hex : null,
    masterFingerprint: id.hex,
    signer: signer,
    network: 'bitcoinMainnet',
    xpub: 'xpub-marker',
    externalDescriptor: "wpkh([${id.hex}/84h/0h/0h]xpub-marker/0/*)",
    internalDescriptor: 'wpkh(xpub-marker/1/*)',
    label: null,
    birthday: null,
    isDefault: false,
  );

  test('deletes a seed no wallet of the view uses', () async {
    expect(await usecase.execute(id), isA<Ok<void, AllSeedViewFailure>>());
    expect(storedSecrets(), isEmpty);
    expect(await messages(), [
      'Seed deleted source=custody',
      'Seed released source=manual',
    ]);
  });

  test('deletes a seed only a watch-only wallet names', () async {
    expect(
      await inventory.inventory.registerWallet(
        wallet('remote'),
        session:
            inventory.inventory.foregroundSession.capture() ??
            (throw StateError('Expected an unlocked test session')),
      ),
      isA<Ok<void, SecretFailure>>(),
    );
    expect(await usecase.execute(id), isA<Ok<void, AllSeedViewFailure>>());
    expect(storedSecrets(), isEmpty);
  });

  test(
    'refuses, and keeps the seed, while a wallet of the view uses it',
    () async {
      expect(
        await inventory.inventory.registerWallet(
          wallet('local'),
          session:
              inventory.inventory.foregroundSession.capture() ??
              (throw StateError('Expected an unlocked test session')),
        ),
        isA<Ok<void, SecretFailure>>(),
      );
      final result = await usecase.execute(id);
      expect((result as Err).failure, isA<AllSeedViewDeleteFailure>());
      expect(storedSecrets(), hasLength(1));
      expect(await messages(), ['Seed delete refused reason=referenced']);
    },
  );

  for (final outcome in ['referenced', 'incomplete', 'throws']) {
    test('an owner outside the view that is $outcome keeps the words, with '
        'the same outcome', () async {
      final owner = _MockSeedOwner();
      references.register(owner);
      if (outcome == 'throws') {
        when(owner.getCustodyFingerprints).thenThrow(Exception('unavailable'));
      } else {
        when(owner.getCustodyFingerprints).thenAnswer(
          (_) async => outcome == 'referenced'
              ? Ok<Set<Fingerprint>, SecretFailure>({id})
              : const Err<Set<Fingerprint>, SecretFailure>(
                  FetchSecretFailure('incomplete'),
                ),
        );
      }
      expect(await usecase.execute(id), isA<Ok<void, AllSeedViewFailure>>());
      expect(storedSecrets(), hasLength(1));
      expect(await messages(), [
        outcome == 'referenced'
            ? 'Seed deletion kept reason=ParentCustodyReferencedFailure'
            : 'Seed deletion kept reason=ParentCustodyInventoryFailure',
        'Seed released source=manual',
      ]);
      // Once nothing holds it, the next completion deletes it.
      when(
        owner.getCustodyFingerprints,
      ).thenAnswer((_) async => const Ok<Set<Fingerprint>, SecretFailure>({}));
      expect(await references.completeDeletions(secrets), isA<Ok>());
      expect(storedSecrets(), isEmpty);
    });
  }

  test('refuses, and keeps the seed, without a tested backup', () async {
    proofs.verified.clear();
    final result = await usecase.execute(id);
    expect((result as Err).failure, isA<AllSeedViewDeleteFailure>());
    expect(storedSecrets(), hasLength(1));
    expect(await messages(), ['Seed delete refused reason=backup_required']);
  });

  test('refuses when the backup state cannot be read', () async {
    proofs.unreadable = true;
    final result = await usecase.execute(id);
    expect((result as Err).failure, isA<AllSeedViewDeleteFailure>());
    expect(storedSecrets(), hasLength(1));
    expect(await messages(), ['Seed delete refused reason=backup_unavailable']);
  });
}
