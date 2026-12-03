import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';
import 'package:secrets/storage.dart'
    show RegisteredWallet, ViewId, ViewSummary;
import 'package:views/src/data/secrets_views_port.dart'
    show BackgroundWrites, viewWalletsOf, viewsFailureOf, withBackground;
import 'package:views/src/domain/entities/view_wallet.dart';
import 'package:views/src/domain/views_failure.dart';

void main() {
  test('every refusal of a proposed PIN maps to the same neutral failure', () {
    for (final failure in const <SecretFailure>[
      PinTooShortFailure(),
      PinTooLongFailure(),
      PinRejectedFailure(),
    ]) {
      expect(
        viewsFailureOf(failure),
        isA<ViewsPinRefusedFailure>(),
        reason: '${failure.runtimeType}',
      );
    }
  });

  test('a cooldown keeps its wait and nothing else', () {
    final failure = viewsFailureOf(
      const PinCooldownFailure(Duration(seconds: 240)),
    );
    expect(
      (failure as ViewsPinCooldownFailure).remaining,
      const Duration(seconds: 240),
    );
  });

  test('a backup refusal keeps exactly the listed seeds', () {
    final seed = Fingerprint('a3f291c0');
    final failure = viewsFailureOf(BackupRequiredFailure([seed]));
    expect((failure as ViewsBackupRequiredFailure).missing, [seed]);
  });

  test('a storage fault stays a visible, generic failure', () {
    for (final failure in const <SecretFailure>[
      BackupStateUnavailableFailure(),
      StoreSecretFailure(),
      FirstPinRequiredFailure(),
    ]) {
      expect(
        viewsFailureOf(failure),
        isA<ViewsUnexpectedFailure>(),
        reason: '${failure.runtimeType}',
      );
    }
  });

  test('view refusals keep their meaning', () {
    expect(
      viewsFailureOf(const LastViewFailure()),
      isA<ViewsLastViewFailure>(),
    );
    expect(viewsFailureOf(const ViewInUseFailure()), isA<ViewsInUseFailure>());
    expect(
      viewsFailureOf(const InvalidViewNameFailure()),
      isA<ViewsInvalidNameFailure>(),
    );
    expect(
      viewsFailureOf(const ViewNotOpenFailure()),
      isA<ViewsUnavailableFailure>(),
    );
  });

  test('a custody hold on a view keeps a generic failure', () {
    expect(
      viewsFailureOf(const SecretInUseFailure()),
      isA<ViewsUnexpectedFailure>(),
    );
  });

  RegisteredWallet wallet(String id, String? fingerprint) => RegisteredWallet(
    id: id,
    secretFingerprint: fingerprint,
    masterFingerprint: '00000000',
    signer: 'local',
    network: 'bitcoin',
    xpub: '',
    externalDescriptor: '',
    internalDescriptor: '',
    label: id,
    birthday: null,
    isDefault: false,
  );

  test('wallets keep their seed, and a watch-only wallet has none', () {
    final result = viewWalletsOf([
      wallet('seeded', 'a3f291c0'),
      wallet('watch', null),
    ]);
    final wallets = (result as Ok<List<ViewWallet>, ViewsFailure>).value;
    expect(wallets.map((wallet) => wallet.secret?.hex), ['a3f291c0', null]);
  });

  test('an unreadable seed fingerprint fails the read instead of hiding the '
      'wallet', () {
    final result = viewWalletsOf([
      wallet('seeded', 'a3f291c0'),
      wallet('broken', 'not-hex'),
    ]);
    expect(
      (result as Err<List<ViewWallet>, ViewsFailure>).failure,
      isA<ViewsUnexpectedFailure>(),
    );
  });

  test('a written background switch shows on its view only', () {
    const views = [
      ViewSummary(
        id: ViewId('a'),
        name: 'A',
        isProtected: true,
        backgroundEnabled: true,
      ),
      ViewSummary(
        id: ViewId('b'),
        name: 'B',
        isProtected: false,
        backgroundEnabled: true,
      ),
    ];
    final updated = withBackground(views, const ViewId('a'), enabled: false);
    expect(updated.map((view) => view.backgroundEnabled), [false, true]);
    expect(updated.map((view) => view.name), ['A', 'B']);
    expect(updated.first.isProtected, isTrue);
  });

  test('a written background switch survives switching away and back, and '
      'is forgotten only at a lock', () {
    ViewSummary stale(String id) => ViewSummary(
      id: ViewId(id),
      name: id,
      isProtected: true,
      backgroundEnabled: true,
    );
    final views = [stale('a'), stale('b')];
    final writes = BackgroundWrites()
      ..remember(const ViewId('a'), enabled: false);
    writes.onSessionChange(locked: false);
    writes.remember(const ViewId('b'), enabled: false);
    writes.onSessionChange(locked: false);
    expect(writes.apply(views).map((view) => view.backgroundEnabled), [
      false,
      false,
    ]);
    writes.onSessionChange(locked: true);
    expect(writes.apply(views).map((view) => view.backgroundEnabled), [
      true,
      true,
    ]);
  });

  test('a write is recorded under the view it started in, even after a '
      'switch, and a failed one is not', () {
    ViewSummary stale(String id) => ViewSummary(
      id: ViewId(id),
      name: id,
      isProtected: true,
      backgroundEnabled: true,
    );
    final writes = BackgroundWrites();
    final session = writes.session;
    writes
      ..record(
        startedIn: const ViewId('a'),
        session: session,
        succeeded: true,
        enabled: false,
      )
      ..onSessionChange(locked: false)
      ..record(
        startedIn: const ViewId('b'),
        session: session,
        succeeded: false,
        enabled: false,
      )
      ..record(
        startedIn: null,
        session: session,
        succeeded: true,
        enabled: false,
      );
    expect(
      writes
          .apply([stale('a'), stale('b')])
          .map((view) => view.backgroundEnabled),
      [false, true],
    );
  });

  test('a write answering after a lock is dropped with its session', () {
    final writes = BackgroundWrites();
    final started = writes.session;
    writes
      ..onSessionChange(locked: true)
      ..record(
        startedIn: const ViewId('a'),
        session: started,
        succeeded: true,
        enabled: false,
      );
    const view = ViewSummary(
      id: ViewId('a'),
      name: 'a',
      isProtected: true,
      backgroundEnabled: true,
    );
    expect(writes.apply([view]).single.backgroundEnabled, isTrue);
  });
}
