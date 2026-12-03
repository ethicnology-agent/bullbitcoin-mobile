import 'dart:async';

import 'package:bb_mobile/localizations.dart';
import 'package:bull_ui/app_theme.dart';
import 'package:bull_ui/bull_ui.dart' show BullErrorState, BullSpacing;
import 'package:material_ui/material_ui.dart';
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
  Future<SessionToken?>? _retirement;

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
    if (_retirement == null) _startRetirement();
  }

  void _startRetirement() {
    setState(() {
      _retirement = Future<SessionToken?>.microtask(_retire);
    });
  }

  Future<SessionToken?> _retire() async {
    SessionToken? target;
    do {
      target = _current;
      await Future.wait([
        WidgetsBinding.instance.endOfFrame,
        Future<void>.sync(widget.endSession),
      ]);
      // A later grant or lock needs its own withdrawal under the new policy.
    } while (mounted && !identical(_current, target));
    return target;
  }

  @override
  Widget build(BuildContext context) {
    final retirement = _retirement;
    if (retirement == null) return widget.builder(context);
    return FutureBuilder<SessionToken?>(
      future: retirement,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done ||
            !identical(_retirement, retirement)) {
          return const SizedBox.shrink();
        }
        if (snapshot.hasError) {
          return _RetirementError(
            onRetry: () {
              if (identical(_retirement, retirement)) _startRetirement();
            },
          );
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !identical(_retirement, retirement)) return;
          if (!identical(_current, snapshot.data)) {
            _startRetirement();
            return;
          }
          widget.replace(_current == null);
          setState(() {
            _retirement = null;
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

final class _RetirementError extends StatelessWidget {
  final VoidCallback onRetry;

  const _RetirementError({required this.onRetry});

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    theme: AppTheme.themeData(AppThemeType.light),
    darkTheme: AppTheme.themeData(AppThemeType.dark),
    home: Builder(
      builder: (context) {
        final loc = AppLocalizations.of(context);
        return Scaffold(
          body: SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(BullSpacing.lg),
                child: BullErrorState(
                  message: loc.oopsSomethingWentWrong,
                  retryLabel: loc.retry,
                  onRetry: onRetry,
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}
