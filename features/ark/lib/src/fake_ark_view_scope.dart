import 'dart:async';

import 'package:primitives/primitives.dart';

import 'domain/ark_failure.dart';
import 'domain/ark_view_scope.dart';

/// A view scope for tests: holds every seed until [held] narrows it, and
/// fails while [failure] is set. Read at each question, like the real one;
/// [switchView] starts a new session, as a lock or a view switch does.
final class FakeArkViewScope implements ArkViewScope {
  Set<Fingerprint>? held;
  ArkFailure? failure;
  final List<Fingerprint> asked = [];
  int _session = 0;

  FakeArkViewScope({this.held});

  /// A new session, holding [held] from now on.
  void switchView({Set<Fingerprint>? held}) {
    _session++;
    this.held = held;
  }

  @override
  Future<Result<Object, ArkFailure>> session() async {
    final failed = failure;
    return failed == null ? Ok(_session) : Err(failed);
  }

  @override
  Future<Result<bool, ArkFailure>> holdsSeed(Fingerprint parent) async {
    asked.add(parent);
    final failed = failure;
    if (failed != null) return Err(failed);
    return Ok(held?.contains(parent) ?? true);
  }
}
