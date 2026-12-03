import 'package:flutter_test/flutter_test.dart';
import 'package:startup/startup.dart';

void main() {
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
