import 'dart:async';

import 'package:bull_recoverbull/bull_recoverbull.dart' show RecoverBullFeature;

import 'package:bull_recoverbull/generated/l10n/recoverbull_localizations.dart';
import 'package:bull_recoverbull/src/domain/entities/backup_monitoring.dart';
import 'package:bull_recoverbull/src/domain/recoverbull_failure.dart';
import 'package:bull_recoverbull/src/domain/repositories/attempt_monitoring_repository.dart';
import 'package:bull_recoverbull/src/domain/usecases/acknowledge_backup_alerts_usecase.dart';
import 'package:bull_recoverbull/src/domain/usecases/watch_backup_monitoring_usecase.dart';
import 'package:bull_recoverbull/src/presentation/backup_monitoring_cubit.dart';
import 'package:bull_recoverbull/src/ui/widgets/backup_alarm_overlay.dart';
import 'package:bull_recoverbull/src/ui/widgets/backup_monitoring_panel.dart';
import 'package:bull_ui/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:bull_recoverbull/testing.dart'
    show wholeInstallationViewForTesting;

void main() {
  _alarmOverlayTest();
  testWidgets(
    'persisted categories render generically and dismiss through the usecase',
    (tester) async {
      final repository = _Monitoring();
      final cubit = BackupMonitoringCubit(
        WatchBackupMonitoringUsecase(
          repository,
          wholeInstallationViewForTesting(),
        ),
        AcknowledgeBackupAlertsUsecase(
          repository,
          wholeInstallationViewForTesting(),
        ),
      );
      addTearDown(() async {
        await cubit.close();
        await repository.changes.close();
      });
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: testBullExtensions),
          localizationsDelegates: RecoverBullFeature.localizationsDelegates,
          supportedLocales: RecoverBullLocalizations.supportedLocales,
          home: Scaffold(body: BackupMonitoringPanel(cubit: cubit)),
        ),
      );
      await tester.pumpAndSettle();
      repository.emit(
        _reading(
          unknown: true,
          alerts: const [
            BackupAlert(9173, BackupAlertKind.unexplainedActivity),
            BackupAlert(9471, BackupAlertKind.lockout),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('this device could not explain'),
        findsOneWidget,
      );
      expect(find.textContaining('coverage is unknown'), findsOneWidget);
      expect(find.textContaining('limited access'), findsOneWidget);
      expect(find.textContaining('9173'), findsNothing);
      expect(
        find.bySemanticsLabel(RegExp('9173|9471|digest|observed_total')),
        findsNothing,
      );
      await tester.tap(find.text('Dismiss alerts'));
      await tester.pumpAndSettle();
      expect(repository.acknowledged, [9173, 9471]);
      expect(find.text('Dismiss alerts'), findsNothing);
      semantics.dispose();
    },
  );
}

// The app mounts the overlay in MaterialApp.builder, above the Navigator.
void _alarmOverlayTest() => testWidgets(
  'the alarm overlay shows a tappable notice above the navigator',
  (tester) async {
    final repository = _Monitoring();
    final cubit = BackupMonitoringCubit(
      WatchBackupMonitoringUsecase(
        repository,
        wholeInstallationViewForTesting(),
      ),
      AcknowledgeBackupAlertsUsecase(
        repository,
        wholeInstallationViewForTesting(),
      ),
    );
    // The overlay closes the cubit it was given when it is disposed.
    addTearDown(repository.changes.close);
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: testBullExtensions),
        localizationsDelegates: RecoverBullFeature.localizationsDelegates,
        supportedLocales: RecoverBullLocalizations.supportedLocales,
        builder: (context, child) => BackupAlarmOverlay(
          create: () => cubit,
          onOpen: (_) => opened++,
          child: child ?? const SizedBox.shrink(),
        ),
        home: const Scaffold(body: Text('home')),
      ),
    );
    repository.emit(
      _reading(
        unknown: false,
        alerts: const [BackupAlert(1, BackupAlertKind.unexplainedActivity)],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    final notice = find.text('Backup monitoring');
    expect(notice, findsOneWidget);
    expect(find.text('home').hitTestable(), findsOneWidget);
    await tester.tap(notice);
    expect(opened, 1);
  },
);

/// One discovered vault, naming no seed, carrying [alerts].
AttributedBackupMonitoring _reading({
  required bool unknown,
  required List<BackupAlert> alerts,
}) => AttributedBackupMonitoring(
  coverageUnknown: false,
  vaults: [(owners: const {}, unknown: unknown)],
  alerts: [for (final alert in alerts) (owners: const {}, alert: alert)],
);

final class _Monitoring extends Fake implements AttemptMonitoringRepository {
  final changes =
      StreamController<
        Result<AttributedBackupMonitoring, RecoverBullFailure>
      >.broadcast();
  final acknowledged = <int>[];
  AttributedBackupMonitoring latest = _reading(unknown: true, alerts: const []);

  void emit(AttributedBackupMonitoring reading) {
    latest = reading;
    changes.add(Ok(reading));
  }

  @override
  Stream<Result<AttributedBackupMonitoring, RecoverBullFailure>>
  watchStatus() => changes.stream;
  @override
  Future<Result<AttributedBackupMonitoring, RecoverBullFailure>>
  status() async => Ok(latest);
  @override
  Future<Result<void, RecoverBullFailure>> acknowledge(
    int acknowledgement,
  ) async {
    acknowledged.add(acknowledgement);
    if (acknowledged.length == 2) {
      emit(_reading(unknown: true, alerts: const []));
    }
    return const Ok(null);
  }
}
