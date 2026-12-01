import 'package:bull_logs/public/logs_facade.dart';
import 'package:material_ui/material_ui.dart';
import 'package:bull_ui/bull_ui.dart';
import 'package:bull_logs/generated/l10n/logs_localizations.dart';

class ShareLogsWidget extends StatefulWidget {
  const ShareLogsWidget({super.key, required this.facade});

  final LogsFacade facade;

  @override
  State<ShareLogsWidget> createState() => _ShareLogsWidgetState();
}

class _ShareLogsWidgetState extends State<ShareLogsWidget> {
  /// Hidden until the logs are known to be allowed to leave the device.
  late final Future<bool> _available = widget.facade.exportAvailable();

  LogsFacade get facade => widget.facade;

  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
    future: _available,
    builder: (context, available) =>
        available.data == true ? _entries(context) : const SizedBox.shrink(),
  );

  Widget _entries(BuildContext context) => Column(
    children: [
      BullSettingsEntryItem(
        icon: Icons.share_sharp,
        title: LogsLocalizations.of(context).logsShareOptionShare,
        onTap: () => _share(context),
      ),
      const Gap(8),
      BullSettingsEntryItem(
        icon: Icons.file_download_outlined,
        title: LogsLocalizations.of(context).logsShareOptionExport,
        onTap: () => _export(context),
      ),
    ],
  );

  Future<void> _share(BuildContext context) async {
    try {
      final result = await facade.shareAll();
      if (result case Err()) throw StateError('share failed');
    } catch (_) {
      if (context.mounted) {
        BullSnackBar.show(
          context,
          message: LogsLocalizations.of(context).logsShareFailedMessage,
        );
      }
    }
  }

  Future<void> _export(BuildContext context) async {
    try {
      final result = await facade.exportAll();
      if (result case Ok(value: false)) return;
      if (result case Err()) throw StateError('export failed');
      if (context.mounted) {
        BullSnackBar.show(
          context,
          message: LogsLocalizations.of(context).logsExportedMessage,
        );
      }
    } catch (_) {
      if (context.mounted) {
        BullSnackBar.show(
          context,
          message: LogsLocalizations.of(context).logsExportFailedMessage,
        );
      }
    }
  }
}
