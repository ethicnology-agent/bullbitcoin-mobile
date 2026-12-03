import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId;
import 'package:views/src/domain/views_failure.dart';
import 'package:views/src/domain/views_port.dart';

/// Builds a port whose session opened the view in use and [deletable], a
/// view holding a seed the view in use does not hold. With [hiddenHolder],
/// a view this session did not open holds that seed too.
typedef DeletionFixture =
    Future<({ViewsPort port, ViewId deletable})> Function({
      required bool hiddenHolder,
    });

/// The deletion contract every [ViewsPort] honours: what the user sees never
/// depends on a view the session did not open. [SecretsViewsPort] joins this
/// suite once secrets defers physical deletion (slice 2).
void deletionContract(String name, DeletionFixture build) {
  group('$name deletion', () {
    Future<(bool, List<ViewId>)> outcome({required bool hiddenHolder}) async {
      final fixture = await build(hiddenHolder: hiddenHolder);
      final result = await fixture.port.delete(fixture.deletable);
      final ok = switch (result) {
        Ok() => true,
        Err<void, ViewsFailure>() => false,
      };
      return (ok, [for (final view in fixture.port.views) view.id]);
    }

    test('succeeds the same whether or not a hidden view holds the seed '
        'only the deleted view shows', () async {
      final shown = await outcome(hiddenHolder: false);
      final hidden = await outcome(hiddenHolder: true);
      expect(shown.$1, isTrue);
      expect(hidden.$1, shown.$1);
      expect(hidden.$2, shown.$2);
    });
  });
}
