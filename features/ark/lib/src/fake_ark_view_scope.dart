import 'package:primitives/primitives.dart';

import 'domain/ark_failure.dart';
import 'domain/ark_view_scope.dart';

/// A view scope for tests: holds every seed until [held] narrows it, and
/// fails while [failure] is set. Read at each question, like the real one.
final class FakeArkViewScope implements ArkViewScope {
  Set<Fingerprint>? held;
  ArkFailure? failure;
  final List<Fingerprint> asked = [];

  FakeArkViewScope({this.held});

  @override
  Future<Result<bool, ArkFailure>> holdsSeed(Fingerprint parent) async {
    asked.add(parent);
    final failed = failure;
    if (failed != null) return Err(failed);
    return Ok(held?.contains(parent) ?? true);
  }
}
