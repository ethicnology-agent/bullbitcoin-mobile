import 'package:access/src/presentation/bloc/pin_code_setting_bloc.dart';
import 'package:flutter/widgets.dart';

/// The commands that must prove the PIN the settings unlock step verified.
/// They close over that PIN and over the flow's own bloc, both fixed by the
/// flow that creates them: a screen can run them, never choose who receives
/// the PIN, and no member returns it.
final class PinSettingCommands {
  final PinCodeSettingBloc _bloc;
  final String? Function() _verifiedPin;

  const PinSettingCommands(this._bloc, this._verifiedPin);

  /// Saves the new PIN chosen in the flow, proving the current one.
  void confirmChange() =>
      _bloc.add(PinCodeSettingPinCodeConfirmed(currentPin: _verifiedPin()));

  /// Removes the PIN, proving the current one.
  void remove() => _bloc.add(PinCodeDelete(currentPin: _verifiedPin()));
}

class PinSettingCommandsScope extends InheritedWidget {
  final PinSettingCommands commands;

  const PinSettingCommandsScope({
    super.key,
    required this.commands,
    required super.child,
  });

  /// The commands of the enclosing settings flow, or null outside one.
  static PinSettingCommands? of(BuildContext context) => context
      .getInheritedWidgetOfExactType<PinSettingCommandsScope>()
      ?.commands;

  @override
  bool updateShouldNotify(PinSettingCommandsScope oldWidget) =>
      commands != oldWidget.commands;
}
