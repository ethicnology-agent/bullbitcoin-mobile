import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId;
import 'package:views/src/domain/views_failure.dart';
import 'package:views/src/domain/views_port.dart';

/// A port whose session opened [remaining] and [deletable]. [deletable]
/// holds [seed], which the view in use does not hold. With `hiddenHolder`, a
/// view this session did not open holds [seed] too; without it, no other view
/// does.
typedef DeletionFixture =
    Future<
      ({
        ViewsPort port,
        ViewId deletable,
        Fingerprint seed,
        List<ViewId> remaining,
      })
    >
    Function({required bool hiddenHolder});

/// The deletion contract every [ViewsPort] honours: what the user sees never
/// depends on a view the session did not open. [SecretsViewsPort] joins this
/// suite once secrets defers physical deletion (slice 2).
void deletionContract(String name, DeletionFixture build) {
  group('$name deletion', () {
    for (final hiddenHolder in [false, true]) {
      test(
        'removes the view holding a seed the view in use lacks, '
        '${hiddenHolder ? 'while' : 'though no'} hidden view holds it',
        () async {
          final fixture = await build(hiddenHolder: hiddenHolder);
          final port = fixture.port;
          Future<Set<Fingerprint>> seedsInUse() async => switch (await port
              .wallets()) {
            Ok(:final value) => {for (final wallet in value) ?wallet.secret},
            Err() => throw StateError('wallets unreadable'),
          };
          expect(await seedsInUse(), isNot(contains(fixture.seed)));
          expect(
            port.views.map((view) => view.id),
            contains(fixture.deletable),
          );

          final result = await port.delete(fixture.deletable);

          expect(result, isA<Ok<void, ViewsFailure>>());
          expect([for (final view in port.views) view.id], fixture.remaining);
          expect(
            port.views.map((view) => view.id),
            isNot(contains(fixture.deletable)),
          );
          expect(await seedsInUse(), isNot(contains(fixture.seed)));
        },
      );
    }
  });
}
