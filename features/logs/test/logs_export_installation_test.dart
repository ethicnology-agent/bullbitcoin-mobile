import 'dart:io';

import 'package:bull_logs/generated/l10n/logs_localizations.dart';
import 'package:bull_logs/src/domain/log_entry.dart';
import 'package:bull_logs/src/domain/logs_failure.dart';
import 'package:bull_logs/src/domain/repositories/logs_repository.dart';
import 'package:bull_logs/src/domain/usecases/check_logs_export_usecase.dart';
import 'package:bull_logs/src/domain/usecases/delete_logs_usecase.dart';
import 'package:bull_logs/src/domain/usecases/export_all_logs_usecase.dart';
import 'package:bull_logs/src/domain/usecases/export_logs_usecase.dart';
import 'package:bull_logs/src/domain/usecases/filter_logs_usecase.dart';
import 'package:bull_logs/src/domain/usecases/load_logs_usecase.dart';
import 'package:bull_logs/src/domain/usecases/share_all_logs_usecase.dart';
import 'package:bull_logs/src/domain/usecases/share_logs_usecase.dart';
import 'package:bull_logs/src/presentation/logs_cubit.dart';
import 'package:bull_logs/src/ui/log_settings_screen.dart';
import 'package:bull_ui/testing.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart';
import 'package:secrets/testing.dart';

import 'support/installation_wide_stores.dart';

final class _Repository implements LogsRepository {
  var reads = 0;
  var shares = 0;
  var exports = 0;

  @override
  Future<Result<List<LogEntry>, LogsFailure>> read() async {
    reads++;
    return const Ok(<LogEntry>[]);
  }

  @override
  Future<Result<void, LogsFailure>> delete() async => const Ok(null);

  @override
  Future<Result<void, LogsFailure>> share(List<LogEntry> entries) async {
    shares++;
    return const Ok(null);
  }

  @override
  Future<Result<bool, LogsFailure>> export(List<LogEntry> entries) async {
    exports++;
    return const Ok(true);
  }
}

final class _StoresOff implements InstallationWideStores {
  const _StoresOff();

  @override
  Future<bool> off() async => true;

  @override
  Stream<bool> get changes => const Stream.empty();
}

void main() {
  group('a protected installation (R3)', () {
    late Directory directory;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('logs-export-');
    });

    tearDown(() => directory.delete(recursive: true));

    test(
      'logs leave the device only in a build without multiple views',
      () async {
        final opened = await openInventoryForTesting(
          directory,
          protected: true,
        );
        addTearDown(opened.close);
        final check = CheckLogsExportUsecase(
          opened.inventory.installationWideStores,
        );
        final repository = _Repository();

        final results = [
          await ShareLogsUsecase(repository, check).execute(const []),
          await ExportLogsUsecase(repository, check).execute(const []),
          await ShareAllLogsUsecase(repository, check).execute(),
          await ExportAllLogsUsecase(repository, check).execute(),
        ];

        expect(await check.execute(), !multiViewSupported);
        if (multiViewSupported) {
          for (final result in results) {
            expect(
              result,
              isA<Err<Object?, LogsFailure>>().having(
                (err) => err.failure,
                'failure',
                isA<LogsExportUnavailableFailure>(),
              ),
            );
          }
          expect(
            (repository.reads, repository.shares, repository.exports),
            (0, 0, 0),
            reason: 'a refused export reads no log',
          );
        } else {
          expect(results, everyElement(isA<Ok<Object?, LogsFailure>>()));
          expect((repository.shares, repository.exports), (2, 2));
        }
      },
    );

    test('without a PIN logs leave the device in every build', () async {
      final opened = await openInventoryForTesting(directory);
      addTearDown(opened.close);
      final check = CheckLogsExportUsecase(
        opened.inventory.installationWideStores,
      );

      expect(await check.execute(), isTrue);
      expect(
        await ShareAllLogsUsecase(_Repository(), check).execute(),
        isA<Ok<void, LogsFailure>>(),
      );
    });
  });

  for (final off in [false, true]) {
    testWidgets('the share entry is ${off ? 'hidden' : 'shown'} while the '
        'installation-wide stores are ${off ? 'off' : 'on'}', (tester) async {
      final repository = _Repository();
      final check = CheckLogsExportUsecase(
        off ? const _StoresOff() : const StoresOn(),
      );
      final cubit = LogsCubit(
        LoadLogsUsecase(repository),
        DeleteLogsUsecase(repository),
        ShareLogsUsecase(repository, check),
        ExportLogsUsecase(repository, check),
        const FilterLogsUsecase(),
      );
      addTearDown(cubit.close);
      await cubit.load();

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: testBullExtensions),
          localizationsDelegates: [LogsLocalizations.delegate],
          supportedLocales: [const Locale('en')],
          home: BlocProvider.value(
            value: cubit,
            child: const LogSettingsScreen(),
          ),
        ),
      );
      await tester.pump();

      expect(find.byTooltip('Share'), off ? findsNothing : findsOneWidget);
      expect(find.byKey(const ValueKey('logs-delete')), findsOneWidget);
    });
  }
}
