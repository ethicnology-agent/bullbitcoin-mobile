import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:secrets/storage.dart' show ForegroundSession, SessionToken;

/// Unmounts the entire session subtree before allowing its replacement to
/// render. Each retirement completes its hooks even if another grant arrives
/// while the old subtree is being disposed.
final class SessionTransition extends StatefulWidget {
  final ForegroundSession session;
  final Future<void> Function() endSession;
  final void Function(bool locked) replace;
  final VoidCallback onUnlock;
  final WidgetBuilder builder;

  const SessionTransition({
    super.key,
    required this.session,
    required this.endSession,
    required this.replace,
    required this.onUnlock,
    required this.builder,
  });

  @override
  State<SessionTransition> createState() => _SessionTransitionState();
}

final class _SessionTransitionState extends State<SessionTransition> {
  late SessionToken? _current;
  late final StreamSubscription<SessionToken?> _subscription;
  Future<void>? _retirement;

  @override
  void initState() {
    super.initState();
    _current = widget.session.capture();
    _subscription = widget.session.changes.listen(_changed);
  }

  void _changed(SessionToken? next) {
    final previous = _current;
    _current = next;
    if (previous == null) {
      if (next != null && _retirement == null) widget.onUnlock();
      return;
    }
    final retirement = _retire(_retirement);
    setState(() {
      _retirement = retirement;
    });
  }

  Future<void> _retire(Future<void>? pending) async {
    if (pending != null) await pending;
    await Future.wait([
      WidgetsBinding.instance.endOfFrame,
      widget.endSession(),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final retirement = _retirement;
    if (retirement == null) return widget.builder(context);
    return FutureBuilder<void>(
      future: retirement,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.done &&
            !snapshot.hasError &&
            identical(_retirement, retirement)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !identical(_retirement, retirement)) return;
            widget.replace(_current == null);
            setState(() {
              _retirement = null;
            });
          });
        }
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
