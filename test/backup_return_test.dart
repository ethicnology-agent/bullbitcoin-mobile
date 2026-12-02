import 'package:bb_mobile/backup_return.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BackupReturn backupReturn;
  late bool returned;
  late bool completed;

  setUp(() {
    backupReturn = BackupReturn();
    returned = false;
    completed = false;
  });

  /// The backup test: two screens, the last one reporting success.
  Future<void> openFlow(BuildContext context) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (context) => TextButton(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => TextButton(
              onPressed: () => returned = backupReturn.returnToOrigin(),
              child: const Text('Got it'),
            ),
          ),
        ),
        child: const Text('Start test'),
      ),
    ),
  );

  testWidgets('a successful test returns to the flow that opened it', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              await backupReturn.open(context, openFlow);
              completed = true;
            },
            child: const Text('Creating Everyday'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Creating Everyday'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start test'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    expect(returned, isTrue);
    expect(completed, isTrue);
    expect(find.text('Creating Everyday'), findsOneWidget);
    expect(backupReturn.returnToOrigin(), isFalse);
  });

  testWidgets('without a waiting flow, success is left to the host', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => openFlow(context),
            child: const Text('Settings'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start test'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    expect(returned, isFalse);
    expect(find.text('Got it'), findsOneWidget);
  });
}
