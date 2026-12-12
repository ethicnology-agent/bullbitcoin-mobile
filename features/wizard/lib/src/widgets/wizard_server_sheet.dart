import 'package:bull_ui/bull_ui.dart';
import 'package:electrum/electrum.dart' show ElectrumUrlParser;
import 'package:mempool/mempool.dart'
    show MempoolUrlParser, MempoolUrlValidationError;
import 'package:wizard/src/wizard_localizations_context.dart';

/// What the user typed, or why it was refused.
sealed class _Parsed {
  const _Parsed();
}

final class _Accepted extends _Parsed {
  const _Accepted(this.address, this.enableSsl);
  final String address;
  final bool enableSsl;
}

final class _Rejected extends _Parsed {
  const _Rejected(this.empty);
  final bool empty;
}

/// `w-privacy-net` → custom server: collects the address of an Electrum or
/// mempool server while the app has no database yet.
///
/// The address is validated with the same parser the runtime uses, but never
/// probed here: the request needs Tor, DNS and the network services that only
/// start after the app is initialised. The sheet therefore says so, and the
/// address is probed once setup finishes; a failed probe keeps it pending.
class WizardServerSheet extends StatefulWidget {
  const WizardServerSheet({
    super.key,
    required this.title,
    required this.hint,
    required this.electrum,
    this.initial,
    this.initialEnableSsl,
  });

  final String title;
  final String hint;

  /// Electrum addresses carry a `:port` and an SSL suffix convention, mempool
  /// addresses carry a scheme; each is parsed by its own runtime parser.
  final bool electrum;

  /// Address already chosen, shown when the sheet is reopened.
  ///
  /// It is the normalized address, so it no longer carries the TLS choice
  /// (`:s` / `:t` suffix or scheme): [initialEnableSsl] carries it back.
  final String? initial;
  final bool? initialEnableSsl;

  @override
  State<WizardServerSheet> createState() => _WizardServerSheetState();
}

class _WizardServerSheetState extends State<WizardServerSheet> {
  // The field is controlled: the state owns the text and the parsed form of
  // that same text, so a rebuild never falls back to the initial address.
  late String _value = widget.initial ?? '';
  late _Parsed _parsed = _parseInput(_value);

  /// A pristine empty field is not an error yet: the message only appears
  /// once the user has typed, or tried to save.
  bool _edited = false;

  /// Re-parsing the stored address would re-derive TLS from a normalized form
  /// that no longer carries it, so an unchanged address keeps the flag it was
  /// saved with.
  _Parsed _parseInput(String input) {
    final initial = widget.initial;
    if (initial != null && input.trim() == initial.trim()) {
      return _Accepted(initial, widget.initialEnableSsl ?? true);
    }
    return _parse(input, electrum: widget.electrum);
  }

  static _Parsed _parse(String input, {required bool electrum}) {
    if (input.trim().isEmpty) return const _Rejected(true);
    if (electrum) {
      final parsed = ElectrumUrlParser.tryParse(input);
      if (parsed == null) return const _Rejected(false);
      return _Accepted(parsed.cleanUrl, parsed.enableSsl);
    }
    try {
      final parsed = MempoolUrlParser.parse(input);
      return _Accepted(parsed.cleanUrl, parsed.enableSsl);
    } on MempoolUrlValidationError {
      return const _Rejected(false);
    }
  }

  void _changed(String value) => setState(() {
    _value = value;
    _edited = true;
    _parsed = _parseInput(value);
  });

  void _save() {
    if (_parsed case _Accepted(:final address, :final enableSsl)) {
      Navigator.of(context).pop((url: address, enableSsl: enableSsl));
    }
  }

  @override
  Widget build(BuildContext context) {
    final loc = context.loc;
    final colors = context.bull;
    final error = switch (_parsed) {
      _Accepted() => null,
      _Rejected() when !_edited => null,
      _Rejected(:final empty) =>
        empty ? loc.wizardServerUrlEmpty : loc.wizardServerUrlInvalid,
    };
    return BullSheetContent(
      title: widget.title,
      respectBottomSafeArea: false,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Gap(BullSpacing.xs),
          BullInputText(
            semanticLabel: loc.wizardServerSheetHint,
            hint: widget.hint,
            value: _value,
            onChanged: _changed,
            autocorrect: false,
            enableSuggestions: false,
          ),
          if (error != null) ...[
            const Gap(BullSpacing.xs),
            // Announce the error without moving focus from the field.
            Semantics(
              liveRegion: true,
              child: BullText(
                error,
                role: BullTextRole.caption,
                color: colors.primaryText,
              ),
            ),
          ],
          const Gap(BullSpacing.sm),
          BullText(
            loc.wizardServerProbeNotice,
            role: BullTextRole.caption,
            color: colors.textMuted,
          ),
        ],
      ),
      footer: Padding(
        padding: const EdgeInsets.only(top: BullSpacing.lg),
        child: BullButton.primary(
          label: loc.wizardSaveButton,
          uppercase: true,
          onPressed: _parsed is _Accepted ? _save : null,
        ),
      ),
    );
  }
}
