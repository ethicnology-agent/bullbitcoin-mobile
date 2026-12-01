import 'dart:async';

import 'package:access/src/access_l10n.dart';
import 'package:bull_logger/bull_logger.dart';
import 'package:access/src/ui/pin_code_unlock_screen.dart';
import 'package:access/src/ui/pin_setting_commands.dart';
import 'package:access/src/presentation/bloc/pin_code_setting_bloc.dart';
import 'package:access/src/presentation/access_failure_l10n.dart';
import 'package:access/src/ui/screens/choose_pin_code_screen.dart';
import 'package:access/src/ui/screens/confirm_pin_code_screen.dart';
import 'package:access/src/ui/screens/pin_settings_screen.dart';
import 'package:access/src/locator.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:bull_ui/bull_ui.dart';

class PinCodeSettingFlow extends StatefulWidget {
  final Future<void> Function(BuildContext) onBackUp;

  const PinCodeSettingFlow({super.key, required this.onBackUp});

  @override
  State<PinCodeSettingFlow> createState() => _PinCodeSettingFlowState();
}

class _PinCodeSettingFlowState extends State<PinCodeSettingFlow> {
  /// The PIN the unlock step verified: private to this route's widget, never
  /// held by the bloc, reached only through [_commands], and forgotten when
  /// the route closes.
  String? _verified;

  /// The flow owns its bloc, so the commands that carry the PIN can only
  /// reach it.
  late final _bloc = accessLocator<PinCodeSettingBloc>();
  late final _commands = PinSettingCommands(_bloc, () => _verified);

  Future<void> Function(BuildContext) get onBackUp => widget.onBackUp;

  @override
  void dispose() {
    _verified = null;
    unawaited(_bloc.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PinSettingCommandsScope(
      commands: _commands,
      child: BlocProvider.value(
        value: _bloc,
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
          child:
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
                        onVerifiedPin: (pin) => _verified = pin,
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
                      return const ChoosePinCodeScreen();
                    case PinCodeSettingStatus.confirm:
                      return const ConfirmPinCodeScreen();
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
