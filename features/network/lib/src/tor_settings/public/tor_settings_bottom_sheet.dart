import 'dart:async';

import 'package:bull_ui/bull_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../network_l10n.dart';
import '../presentation/tor_settings_cubit.dart';
import 'tor_settings_panel.dart';

final class TorSettingsBottomSheet extends StatelessWidget {
  const TorSettingsBottomSheet({super.key});

  static Future<void> show(BuildContext context) {
    final cubit = context.read<TorSettingsCubit>();
    unawaited(cubit.refreshSettings());
    return BullBottomSheet.show<void>(
      context: context,
      child: BlocProvider.value(
        value: cubit,
        child: const TorSettingsBottomSheet(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => BullSheetContent(
    title: context.loc.torSettingsTitle,
    body: const TorSettingsPanel(),
  );
}
