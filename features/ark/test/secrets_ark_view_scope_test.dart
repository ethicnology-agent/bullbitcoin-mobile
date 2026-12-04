import 'dart:io';

import 'package:bull_ark/src/data/secrets_ark_view_scope.dart';
import 'package:bull_ark/src/domain/ark_failure.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legacy_storage/coordination.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/migration.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';

T _value<T, F extends Failure>(Result<T, F> result) =>
    (result as Ok<T, F>).value;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('maps active view ownership and unreadable sessions for Ark', () async {
    FakeSecureStoragePlatform().install();
    final directory = await Directory.systemTemp.createTemp('ark-view-scope-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/secrets.sqlite');
    final gate = NativeFileGate(File('${directory.path}/gate'));
    final exclusive = await gate.acquire(
      exclusive: true,
      timeout: Duration.zero,
    ) as ExclusiveAdmission;
    try {
      final owner = _value(
        await SecretsImport(file: file).prepare(exclusive, OwnerOrigin.fresh),
      );
      try {
        expect(await owner.initializeFresh(), isA<Ok>());
      } finally {
        expect(await owner.close(), isA<Ok>());
      }
    } finally {
      await exclusive.close();
    }
    final admission = await gate.acquire(
      exclusive: false,
      timeout: Duration.zero,
    ) as RuntimeAdmission;
    addTearDown(admission.close);
    final inventory = _value(
      await SecretsInventory.open(
        authority: SessionAuthority(),
        file: file,
        admission: admission,
      ),
    );
    addTearDown(inventory.close);
    final opened = inventory.openedViews;
    final first = inventory.viewScope.capture();
    if (opened == null || first == null) fail('Expected an open view');
    final other = _value(
      await opened.administration(first.token).create(name: 'Other'),
    );

    Future<void> addSeed(String fingerprint, String id) =>
        inventory.insertWalletInViewForTesting(
          view: other.id.value,
          wallet: RegisteredWallet(
            id: id,
            network: 'bitcoinTestnet',
            masterFingerprint: fingerprint,
            secretFingerprint: fingerprint,
            signer: 'local',
            xpub: 'public-key-marker',
            externalDescriptor: 'wpkh(public-key-marker/0/*)',
            internalDescriptor: 'wpkh(public-key-marker/1/*)',
            label: '',
            birthday: null,
            isDefault: false,
          ),
        );

    final parent = Fingerprint('aabbccdd');
    await addSeed(parent.hex, 'wpkh([aabbccdd/84h/1h/0h])');
    final ark = SecretsArkViewScope(inventory.viewScope);
    final storageFailure = isA<Err<Object, ArkFailure>>().having(
      (error) => error.failure,
      'failure',
      isA<ArkFeatureStorageFailure>(),
    );

    expect(_value(await ark.session()), first.token);
    expect(_value(await ark.holdsSeed(parent)), isFalse);
    expect(await opened.activate(other.id, session: first.token), isA<Ok>());
    expect(_value(await ark.session()), isNot(first.token));
    expect(_value(await ark.holdsSeed(parent)), isTrue);
    await addSeed('malformed', 'broken-wallet');
    expect(await ark.holdsSeed(parent), storageFailure);
    await inventory.lock();
    expect(await ark.session(), storageFailure);
    expect(await ark.holdsSeed(parent), storageFailure);
  });
}
