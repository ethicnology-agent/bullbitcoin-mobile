import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legacy_storage/coordination.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/migration.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';
import 'package:views/src/data/secrets_views_port.dart';
import 'package:views/src/domain/entities/view_pin_plan.dart';
import 'package:views/src/domain/entities/view_selection.dart';
import 'package:views/src/domain/entities/wallet_unit.dart';
import 'package:views/src/domain/views_failure.dart';

/// A watch-only wallet row of the view in use.
RegisteredWallet _watchOnly(String name) => RegisteredWallet(
  id: '$name[01234567/84h/1h/0h]',
  secretFingerprint: null,
  masterFingerprint: '',
  signer: 'none',
  network: 'bitcoinTestnet',
  xpub: 'public-key-marker',
  externalDescriptor: "wpkh([01234567/84'/1'/7']public-key-marker/0/*)",
  internalDescriptor: 'wpkh(public-key-marker/1/*)',
  label: name,
  birthday: '2026-11-21T00:00:00Z',
  isDefault: false,
);

T _ok<T, F extends Failure>(Result<T, F> result) {
  expect(result, isA<Ok<T, F>>());
  return (result as Ok<T, F>).value;
}

/// The port over a real inventory file. The gate is a compile-time constant,
/// so this runs with `--dart-define=BULL_MULTI_VIEW=true`
/// (`make secrets-multiview-test`) and is skipped otherwise.
void main() => group(
  'with the multiple-view build',
  _suite,
  skip: multiViewSupported
      ? false
      : 'run with --dart-define=BULL_MULTI_VIEW=true',
);

void _suite() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late RuntimeAdmission admission;
  late SecretsInventory inventory;
  late SecretsViewsPort port;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('views-port-');
    FakeSecureStoragePlatform().install();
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
      _ok(await owner.initializeFresh());
      _ok(await owner.close());
    } finally {
      await exclusive.close();
    }
    admission = await gate.acquire(
      exclusive: false,
      timeout: Duration.zero,
    ) as RuntimeAdmission;
    inventory = _ok(
      await SecretsInventory.open(
        file: file,
        admission: admission,
        authority: SessionAuthority(),
      ),
    );
    await inventory.lock();
    _ok(await inventory.authenticate(''));
    _ok(await inventory.registerWallet(_watchOnly('kept')));
    _ok(await inventory.registerWallet(_watchOnly('left')));
    port = SecretsViewsPort(inventory);
  });

  tearDown(() async {
    await port.close();
    await inventory.close();
    await admission.close();
    await directory.delete(recursive: true);
  });

  test('the selection and the first PIN reach the inventory', () async {
    final units = WalletUnit.group(_ok(await port.wallets()));
    expect(units, hasLength(2));
    final kept = units.firstWhere(
      (unit) => unit.wallets.single.label == 'kept',
    );
    final created = _ok(
      await port.create(
        'Everyday',
        selection: ViewSelection([kept]),
        plan: ViewPinPlan.everyView,
        pins: const ['2580'],
      ),
    );
    expect(created.isProtected, isTrue);
    expect(port.views.map((view) => view.isProtected), [true, true]);
    _ok(await port.activate(created.id));
    final wallets = _ok(await port.wallets());
    expect(wallets.map((wallet) => wallet.label), ['kept']);
  });

  test('a PIN of its own without the current PIN is refused and writes '
      'nothing', () async {
    final units = WalletUnit.group(_ok(await port.wallets()));
    _ok(
      await port.create(
        'Everyday',
        selection: ViewSelection([units.first]),
        plan: ViewPinPlan.everyView,
        pins: const ['2580'],
      ),
    );
    final refused = await port.create(
      'Decoy',
      selection: ViewSelection([units.last]),
      plan: ViewPinPlan.own,
      pins: const ['3691'],
    );
    expect((refused as Err).failure, isA<ViewsPinRefusedFailure>());
    expect(port.views, hasLength(2));
    final own = _ok(
      await port.create(
        'Decoy',
        selection: ViewSelection([units.last]),
        plan: ViewPinPlan.own,
        pins: const ['3691'],
        currentPin: '2580',
      ),
    );
    expect(own.backgroundEnabled, isFalse);
  });
}
