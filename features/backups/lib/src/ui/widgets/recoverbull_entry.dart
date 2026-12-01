import 'package:flutter/widgets.dart';

/// A RecoverBull entry, shown only once RecoverBull is known to be available:
/// it is off while a PIN protects a build with multiple views (R3).
class RecoverBullEntry extends StatefulWidget {
  final Future<bool> Function() available;
  final Widget child;

  const RecoverBullEntry({
    super.key,
    required this.available,
    required this.child,
  });

  @override
  State<RecoverBullEntry> createState() => _RecoverBullEntryState();
}

class _RecoverBullEntryState extends State<RecoverBullEntry> {
  late final Future<bool> _available = widget.available();

  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
    future: _available,
    builder: (context, available) =>
        available.data == true ? widget.child : const SizedBox.shrink(),
  );
}
