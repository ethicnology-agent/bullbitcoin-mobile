import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:primitives/primitives.dart' show Err, Failure, Result;
import 'package:secrets/storage.dart' show ForegroundSession, SessionToken;
import 'package:startup/startup.dart'
    show SessionEngineRestartRequired, SessionRetirementErrorScreen;

/// Unmounts the entire session subtree before allowing its replacement to
/// render. Each retirement completes its hooks even if another grant arrives
/// while the old subtree is being disposed.
final class SessionTransition extends StatefulWidget {
  final ForegroundSession session;
  final Future<Result<void, Failure>> Function()? prepareInitialSession;
  final Future<void> Function() endSession;
  final void Function(bool locked) replace;
  final VoidCallback onUnlock;
  final WidgetBuilder builder;
  final Future<Locale?> Function()? readLocale;

  const SessionTransition({
    super.key,
    required this.session,
    this.prepareInitialSession,
    required this.endSession,
    required this.replace,
    required this.onUnlock,
    required this.builder,
    this.readLocale,
  });

  @override
  State<SessionTransition> createState() => _SessionTransitionState();
}

final class _SessionTransitionState extends State<SessionTransition> {
  late SessionToken? _current;
  late final StreamSubscription<SessionToken?> _subscription;
  Future<int?>? _retirement;
  Future<Locale?>? _failureLocale;
  var _sessionRevision = 0;
  var _initialSessionPrepared = false;
  var _replaceAfterRetirement = false;

  @override
  void initState() {
    super.initState();
    _current = widget.session.capture();
    _subscription = widget.session.changes.listen(_changed);
    if (widget.prepareInitialSession != null) {
      _retirement = Future<int?>.microtask(_retire);
    }
  }

  void _changed(SessionToken? next) {
    final previous = _current;
    _current = next;
    _sessionRevision++;
    if (previous == null && _retirement == null) {
      if (next != null) widget.onUnlock();
      return;
    }
    _replaceAfterRetirement = true;
    if (_retirement == null) _startRetirement();
  }

  void _startRetirement() {
    setState(() {
      _failureLocale = null;
      _retirement = Future<int?>.microtask(_retire);
    });
  }

  Future<int?> _retire() async {
    if (!_initialSessionPrepared) {
      if (await widget.prepareInitialSession?.call() case Err()) return null;
      _initialSessionPrepared = true;
    }
    if (!_replaceAfterRetirement || !mounted) return _sessionRevision;

    int target;
    do {
      target = _sessionRevision;
      await Future.wait([
        WidgetsBinding.instance.endOfFrame,
        Future<void>.sync(widget.endSession),
      ]);
      // A later grant or lock needs its own withdrawal under the new policy.
    } while (mounted && _sessionRevision != target);
    return target;
  }

  @override
  Widget build(BuildContext context) {
    final retirement = _retirement;
    if (retirement == null) return widget.builder(context);
    return FutureBuilder<int?>(
      future: retirement,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done ||
            !identical(_retirement, retirement)) {
          return const SizedBox.shrink();
        }
        final revision = snapshot.data;
        if (revision == null) {
          final locale = _failureLocale ??= widget.readLocale?.call();
          return FutureBuilder<Locale?>(
            future: locale,
            builder: (context, localeSnapshot) {
              if (localeSnapshot.connectionState == ConnectionState.waiting) {
                return const SizedBox.shrink();
              }
              return SessionRetirementErrorScreen(
                locale: localeSnapshot.data,
                onRetry: snapshot.error is SessionEngineRestartRequired
                    ? null
                    : () {
                        if (identical(_retirement, retirement)) {
                          _startRetirement();
                        }
                      },
              );
            },
          );
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !identical(_retirement, retirement)) return;
          if (_sessionRevision != revision) {
            _startRetirement();
            return;
          }
          if (_replaceAfterRetirement) widget.replace(_current == null);
          setState(() {
            _retirement = null;
            _replaceAfterRetirement = false;
          });
        });
        return const SizedBox.shrink();
      },
    );
  }

  @override
  void dispose() {
    unawaited(_subscription.cancel());
    super.dispose();
  }
}
