import 'package:backups/src/presentation/cubit/backup_settings_cubit.dart';
import 'package:backups/src/ui/screens/backup_settings_screen.dart';
import 'package:backups/backups.dart';
import 'package:bull_ui/testing.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:secrets/storage.dart' show multiViewSupported;
import 'package:material_ui/material_ui.dart';

class _BackupCubit extends Fake implements BackupSettingsCubit {
  @override
  BackupSettingsState get state => BackupSettingsState();

  @override
  Stream<BackupSettingsState> get stream => const Stream.empty();
}

void main() {
  Future<void> pumpScreen(
    WidgetTester tester, {
    VoidCallback? open,
    bool recoverBullAvailable = true,
    Stream<bool> recoverBullChanges = const Stream.empty(),
  }) => tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(extensions: testBullExtensions),
      localizationsDelegates: const [BackupsFeature.localizationsDelegate],
      home: BlocProvider<BackupSettingsCubit>.value(
        value: _BackupCubit(),
        child: BackupSettingsScreen(
          recoverBullAvailable: () async => recoverBullAvailable,
          recoverBullChanges: () => recoverBullChanges,
          onExportTransactions: () {},
          onOpenAutomaticBackup: open,
        ),
      ),
    ),
  );

  testWidgets('automatic backup stays hidden before host setup', (
    tester,
  ) async {
    await pumpScreen(tester);

    expect(find.text('Automatic backup'), findsNothing);
    expect(find.text('Money backup'), findsOneWidget);
    expect(find.text('Data backup'), findsOneWidget);
    expect(find.text('Labels'), findsOneWidget);
    expect(find.text('Transaction History'), findsOneWidget);
  });

  testWidgets('opens the supplied automatic backup action', (tester) async {
    var opens = 0;
    await pumpScreen(tester, open: () => opens++);

    final entry = find.text('Automatic backup');
    expect(find.text('Unknown'), findsOneWidget);
    await tester.ensureVisible(entry);
    await tester.tap(entry);

    expect(opens, 1);
  });

  testWidgets('a release build shows the RecoverBull entry on the first '
      'frame, whatever the availability; a build with multiple views waits '
      'for it and hides it when it turns off (R3)', (tester) async {
    final changes = StreamController<bool>.broadcast();
    addTearDown(changes.close);
    await pumpScreen(tester, recoverBullChanges: changes.stream);

    expect(
      find.text('Recoverbull'),
      multiViewSupported ? findsNothing : findsOneWidget,
      reason: 'no layout shift in a release build',
    );

    await tester.pump();
    expect(find.text('Recoverbull'), findsOneWidget);

    changes.add(false);
    await tester.pump();
    expect(
      find.text('Recoverbull'),
      multiViewSupported ? findsNothing : findsOneWidget,
    );
  });

  testWidgets('a release build keeps the entry even if RecoverBull reports '
      'itself off', (tester) async {
    await pumpScreen(tester, recoverBullAvailable: false);
    await tester.pump();

    expect(
      find.text('Recoverbull'),
      multiViewSupported ? findsNothing : findsOneWidget,
    );
  });
}
