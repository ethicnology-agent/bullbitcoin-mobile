import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:secrets/storage.dart' show multiViewSupported;

/// A RecoverBull entry. A build without multiple views shows it at once, as
/// it always did. A build with them shows it only once RecoverBull is known
/// to be available, and hides it as soon as [changes] reports it off (R3).
class RecoverBullEntry extends StatefulWidget {
  final Future<bool> Function() available;
  final Stream<bool> changes;
  final Widget child;

  const RecoverBullEntry({
    super.key,
    required this.available,
    required this.changes,
    required this.child,
  });

  @override
  State<RecoverBullEntry> createState() => _RecoverBullEntryState();
}

class _RecoverBullEntryState extends State<RecoverBullEntry> {
  bool _available = false;
  StreamSubscription<bool>? _changes;

  @override
  void initState() {
    super.initState();
    if (!multiViewSupported) return;
    _changes = widget.changes.listen(_show);
    unawaited(widget.available().then(_show));
  }

  void _show(bool available) {
    if (mounted && available != _available) {
      setState(() => _available = available);
    }
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => !multiViewSupported || _available
      ? widget.child
      : const SizedBox.shrink();
}
