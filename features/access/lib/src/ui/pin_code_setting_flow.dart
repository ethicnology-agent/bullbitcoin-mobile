import 'package:access/src/access_l10n.dart';
import 'package:bull_logger/bull_logger.dart';
import 'package:access/src/ui/pin_code_unlock_screen.dart';
import 'package:access/src/presentation/bloc/pin_code_setting_bloc.dart';
import 'package:access/src/presentation/access_failure_l10n.dart';
import 'package:access/src/ui/screens/choose_pin_code_screen.dart';
import 'package:access/src/ui/screens/confirm_pin_code_screen.dart';
import 'package:access/src/ui/screens/pin_settings_screen.dart';
import 'package:access/src/ui/pin_entry.dart';
import 'package:access/src/locator.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:bull_ui/bull_ui.dart';

class PinCodeSettingFlow extends StatelessWidget {
  final Future<void> Function(BuildContext) onBackUp;

  const PinCodeSettingFlow({super.key, required this.onBackUp});

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => accessLocator<PinCodeSettingBloc>(),
      child: BlocListener<PinCodeSettingBloc, PinCodeSettingState>(
        listenWhen: (previous, current) => previous.status != current.status,
        listener: (context, state) {
          switch (state.status) {
            case PinCodeSettingStatus.success:
              log.info('Pin Code Set Successfully');
              context.pop();
            case PinCodeSettingStatus.failure:
              log.info('Pin Code Set Failed');
              if (state.failure case final failure?) {
                BullSnackBar.show(
                  context,
                  message: failure.toTranslated(context),
                );
              }
              context.pop();
            case PinCodeSettingStatus.deleted:
              log.info('Pin Code Deleted');
              context.pop();
            case PinCodeSettingStatus.backupRequired:
              // The settings screen explains the requirement in place and
              // offers the backup; redirecting here left Create PIN dead on
              // return, as this listener only fires on a status change.
              log.warning('Backup required before setting PIN');
            default:
              break;
          }
        },
        child: _PinEntries(
          builder: (context, chosen, confirmation) =>
              BlocSelector<
                PinCodeSettingBloc,
                PinCodeSettingState,
                PinCodeSettingStatus
              >(
                selector: (state) => state.status,
                builder: (context, status) {
                  switch (status) {
                    case PinCodeSettingStatus.initializing:
                      return _PinSettingProgress(
                        title: context.loc.pinCodeLoading,
                        description: context.loc.pinCodeCheckingStatus,
                      );
                    case PinCodeSettingStatus.unlock:
                      return PinCodeUnlockScreen(
                        onSuccess: () => context.read<PinCodeSettingBloc>().add(
                          const PinCodeSettingStarted(),
                        ),
                        canPop: true,
                      );
                    case PinCodeSettingStatus.settings:
                    case PinCodeSettingStatus.backupRequired:
                      return PinSettingsScreen(
                        onBackUp: () async {
                          final bloc = context.read<PinCodeSettingBloc>();
                          await onBackUp(context);
                          // Re-check once the user comes back from the backup.
                          if (!bloc.isClosed) {
                            bloc.add(const PinCodeSettingInitialized());
                          }
                        },
                      );
                    case PinCodeSettingStatus.choose:
                      return ChoosePinCodeScreen(entry: chosen);
                    case PinCodeSettingStatus.confirm:
                      return ConfirmPinCodeScreen(
                        chosen: chosen,
                        confirmation: confirmation,
                      );
                    case PinCodeSettingStatus.success:
                    case PinCodeSettingStatus.deleted:
                    case PinCodeSettingStatus.failure:
                      return _PinSettingProgress(
                        title: context.loc.pinCodeProcessing,
                        description: context.loc.pinCodeSettingUp,
                      );
                  }
                },
              ),
        ),
      ),
    );
  }
}

/// Holds the new PIN and its confirmation while they are typed, across the
/// choose and confirm screens, outside the bloc's state. Both are forgotten as
/// soon as the flow leaves those screens.
class _PinEntries extends StatefulWidget {
  const _PinEntries({required this.builder});

  final Widget Function(
    BuildContext context,
    PinEntry chosen,
    PinEntry confirmation,
  )
  builder;

  @override
  State<_PinEntries> createState() => _PinEntriesState();
}

class _PinEntriesState extends State<_PinEntries> {
  late final PinEntry _chosen = PinEntry(
    maxLength: context.read<PinCodeSettingBloc>().state.maxPinCodeLength,
  );
  late final PinEntry _confirmation = PinEntry(
    maxLength: context.read<PinCodeSettingBloc>().state.maxPinCodeLength,
  );

  @override
  void dispose() {
    for (final entry in [_chosen, _confirmation]) {
      entry
        ..clear()
        ..dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      BlocListener<PinCodeSettingBloc, PinCodeSettingState>(
        listenWhen: (previous, current) => previous.status != current.status,
        listener: (context, state) {
          switch (state.status) {
            case PinCodeSettingStatus.choose:
              _confirmation.clear();
            case PinCodeSettingStatus.confirm:
              break;
            default:
              _chosen.clear();
              _confirmation.clear();
          }
        },
        child: widget.builder(context, _chosen, _confirmation),
      );
}

class _PinSettingProgress extends StatelessWidget {
  const _PinSettingProgress({required this.title, required this.description});

  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    return BullScaffold(
      backgroundColor: context.bull.surface,
      body: BullStackedPage(
        bottomChild: const SizedBox.shrink(),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(40, 0, 40, 30),
            child: Column(
              children: [
                const BullLoader.large(),
                const Gap(BullSpacing.md),
                Semantics(
                  header: true,
                  child: BullText(
                    title,
                    role: BullTextRole.subtitle,
                    fontWeight: FontWeight.bold,
                    textAlign: TextAlign.center,
                  ),
                ),
                const Gap(BullSpacing.md),
                BullText(
                  description,
                  role: BullTextRole.label,
                  fontWeight: FontWeight.w400,
                  textAlign: TextAlign.center,
                  maxLines: 3,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
