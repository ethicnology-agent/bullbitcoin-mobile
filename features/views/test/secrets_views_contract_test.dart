import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legacy_storage/coordination.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/migration.dart';
import 'package:secrets/custody.dart' show CustodyHold;
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';
import 'package:views/src/data/secrets_views_port.dart';
import 'package:views/src/domain/entities/new_view_protection.dart';
import 'package:views/src/domain/entities/view_selection.dart';
import 'package:views/src/domain/entities/wallet_unit.dart';
import 'package:views/src/domain/views_failure.dart';

import 'support/views_port_contract.dart';

final _seed = Fingerprint('abcdef01');
final _selected = ViewSelection([SeedUnit(_seed, const [])]);
final _empty = ViewSelection(const []);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  deletionContract('SecretsViewsPort', ({required hiddenHolder}) async {
    final (inventory, port) = await _open();
    final remaining = _ok(
      await port.create(
        name: 'Everyday',
        selection: _empty,
        protection: const NewViewProtection.inherit(),
      ),
    );
    final deletable = _ok(
      await port.create(
        name: 'Savings',
        selection: _selected,
        protection: const NewViewProtection.everyView('582039'),
      ),
    );
    if (hiddenHolder) {
      _ok(await port.setPin(const ViewId(defaultViewId), '630859'));
    }
    _ok(await port.activate(remaining.id));
    if (!hiddenHolder) {
      _ok(await port.delete(const ViewId(defaultViewId)));
    }
    await inventory.lock();
    _ok(await inventory.authenticate('582039'));
    expect(port.active, remaining.id);
    return (
      port: port,
      deletable: deletable.id,
      seed: _seed,
      remaining: [remaining.id],
    );
  });

  test('first protection preflights seeds outside the active view', () async {
    final (_, port) = await _open(backupVerified: false);
    final emptyView = _ok(
      await port.create(
        name: 'Empty',
        selection: _empty,
        protection: const NewViewProtection.inherit(),
      ),
    );
    _ok(await port.activate(emptyView.id));
    expect(_ok(await port.unbacked(secrets: {}, everyView: true)), [_seed]);
    expect(_ok(await port.unbacked(secrets: {}, everyView: false)), isEmpty);
    expect(
      await port.create(
        name: 'Decoy',
        selection: _empty,
        protection: const NewViewProtection.split(
          everyView: '582039',
          own: '630859',
        ),
      ),
      isA<Err<ViewSummary, ViewsFailure>>().having(
        (result) => result.failure,
        'failure',
        isA<ViewsBackupRequiredFailure>(),
      ),
    );
    expect(port.views, hasLength(2));
    expect(port.views.every((view) => !view.isProtected), isTrue);
  });
}

Future<(SecretsInventory, SecretsViewsPort)> _open({
  bool backupVerified = true,
}) async {
  FakeSecureStoragePlatform().install();
  final directory = await Directory.systemTemp.createTemp('views-contract-');
  addTearDown(() => directory.delete(recursive: true));
  final file = File('${directory.path}/secrets.sqlite');
  final gate = NativeFileGate(File('${directory.path}/gate'));
  final exclusive = await gate.acquire(
    exclusive: true,
    timeout: Duration.zero,
  ) as ExclusiveAdmission;
  try {
    final owner = _ok(
      await SecretsImport(file: file).prepare(exclusive, OwnerOrigin.fresh),
    );
    try {
      _ok(await owner.initializeFresh());
    } finally {
      _ok(await owner.close());
    }
  } finally {
    await exclusive.close();
  }
  final admission = await gate.acquire(
    exclusive: false,
    timeout: Duration.zero,
  ) as RuntimeAdmission;
  addTearDown(admission.close);
  final inventory = _ok(
    await SecretsInventory.open(
      file: file,
      admission: admission,
      authority: SessionAuthority(),
      backupVerification: FakeInventoryBackups(
        verified: {if (backupVerified) _seed},
      ),
      viewWalletDependencies: (_, _) async => CustodyHold.none,
    ),
  );
  addTearDown(inventory.close);
  await inventory.insertWalletInViewForTesting(
    view: defaultViewId,
    wallet: RegisteredWallet(
      id: 'wallet[abcdef01/84h/1h/0h]',
      secretFingerprint: _seed.hex,
      masterFingerprint: _seed.hex,
      signer: 'local',
      network: 'bitcoinTestnet',
      xpub: 'public-key-marker',
      externalDescriptor: "wpkh([abcdef01/84'/1'/0']public-key-marker/0/*)",
      internalDescriptor: 'wpkh(public-key-marker/1/*)',
      label: 'Savings',
      birthday: null,
      isDefault: false,
    ),
  );
  final port = SecretsViewsPort(inventory);
  addTearDown(port.close);
  return (inventory, port);
}

T _ok<T, F extends Failure>(Result<T, F> result) => switch (result) {
  Ok(:final value) => value,
  Err(:final failure) => fail('unexpected ${failure.runtimeType}'),
};
