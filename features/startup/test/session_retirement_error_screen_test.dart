import 'package:flutter_test/flutter_test.dart';
import 'package:startup/startup.dart';
import 'package:startup/generated/l10n/startup_localizations.dart';
import 'package:material_ui/material_ui.dart' show Locale;

void main() {
  test('retirement retry labels use the existing localized actions', () async {
    for (final entry in const {
      'ar': 'إعادة المحاولة',
      'cs': 'Zkusit znovu',
      'el': 'Επανάληψη',
      'fa': 'تلاش مجدد',
      'ko': '다시 시도',
      'pt': 'Tentar novamente',
      'ru': 'Повторить',
      'th': 'ลองอีกครั้ง',
      'tr': 'Tekrar dene',
      'uk': 'Повторити',
      'zh': '重试',
    }.entries) {
      final loc = await StartupLocalizations.delegate.load(Locale(entry.key));
      expect(loc.retry, entry.value, reason: entry.key);
    }
    final brazilianPortuguese = await StartupLocalizations.delegate.load(
      const Locale('pt', 'BR'),
    );
    expect(brazilianPortuguese.retry, 'Tentar novamente');
  });

  testWidgets('restart instruction uses the selected locale and is a heading', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      const SessionRetirementErrorScreen(onRetry: null, locale: Locale('fr')),
    );
    await tester.pumpAndSettle();

    final instruction = find.text('Fermez et rouvrez l’application.');
    expect(instruction, findsOneWidget);
    expect(
      tester.getSemantics(instruction),
      matchesSemantics(
        label: 'Fermez et rouvrez l’application.',
        isHeader: true,
      ),
    );
    semantics.dispose();
  });

  testWidgets('retirement error shows a generic message and invokes retry', (
    tester,
  ) async {
    var retries = 0;
    await tester.pumpWidget(
      SessionRetirementErrorScreen(onRetry: () => retries++),
    );
    expect(find.text('Oops! Something went wrong'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    expect(retries, 1);
  });
}
