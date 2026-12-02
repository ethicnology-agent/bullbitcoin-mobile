import 'package:access/setup.dart';
import 'package:access/src/domain/access_failure.dart';
import 'package:access/src/presentation/access_failure_l10n.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('PIN refusals say why the PIN was not changed', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AccessLocalizations.localizationsDelegates,
        supportedLocales: AccessLocalizations.supportedLocales,
        home: Builder(
          builder: (built) {
            context = built;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    final loc = AccessLocalizations.of(context);
    expect(
      const AccessPinTooShortFailure().toTranslated(context),
      loc.pinCodeTooShortError,
    );
    expect(
      const AccessPinCooldownFailure(42).toTranslated(context),
      loc.appUnlockTryAgainIn(42),
    );
    expect(
      const AccessPinRemovalRefusedFailure().toTranslated(context),
      loc.pinCodeRemovalRefused,
    );
  });
}
