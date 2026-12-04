import 'package:primitives/primitives.dart';
import 'package:labels/src/domain/labels_converter_port.dart';
import 'package:labels/src/domain/labels_converter_port_registry.dart';
import 'package:labels/src/domain/labels_repository_port.dart';
import 'package:labels/src/domain/labels_view_scope.dart';
import 'package:labels/src/domain/usecases/export_labels_usecase.dart';
import 'package:labels/src/domain/wallet_freeze_port.dart';
import 'package:labels/src/domain/formatted_labels.dart';
import 'package:labels/src/domain/label_failure.dart';
import 'package:labels/src/domain/label_entity.dart';
import 'package:labels/src/domain/label_format.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockRepository extends Mock implements LabelsRepositoryPort {}

class _MockWalletFreeze extends Mock implements WalletFreezePort {}

/// A view holding [held] (every wallet when null); [broken] fails the read.
/// [switchView] moves the session to another view.
final class _FakeViewScope implements LabelsViewScope, LabelsView {
  final Set<String>? held;
  final bool broken;
  final bool unreadable;
  final asked = <String>[];
  var _current = true;

  _FakeViewScope({this.held, this.broken = false, this.unreadable = false});

  void switchView() => _current = false;

  @override
  Future<Result<LabelsView, LabelFailure>> current() async =>
      unreadable ? const Err(LabelUnexpectedFailure()) : Ok(this);

  @override
  bool get isCurrent => _current;

  @override
  Future<Result<bool, LabelFailure>> holdsWallet(String walletId) async {
    asked.add(walletId);
    if (broken) return const Err(LabelUnexpectedFailure());
    return Ok(held?.contains(walletId) ?? true);
  }
}

class _StubConverter implements LabelsConverterPort {
  List<({String walletId, String txId, int vout})>? exportedFrozen;

  @override
  FormattedLabels convertTo({
    required format,
    required labels,
    frozen = const [],
  }) {
    exportedFrozen = frozen;
    return FormattedLabelsBIP329(jsonl: '{"type":"tx"}');
  }

  @override
  convertFrom(FormattedLabels labels) => throw UnimplementedError();

  @override
  int maxImportBytes(format) => throw UnimplementedError();
}

void main() {
  late _MockRepository repository;
  late _MockWalletFreeze walletFreeze;
  late _StubConverter converter;
  late ExportLabelsUsecase usecase;

  ExportLabelsUsecase inView(_FakeViewScope view) => ExportLabelsUsecase(
    labelRepository: repository,
    converterRegistry: LabelsConverterPortRegistry({
      LabelFormat.bip329: converter,
    }),
    walletFreeze: walletFreeze,
    views: view,
  );

  setUp(() {
    repository = _MockRepository();
    walletFreeze = _MockWalletFreeze();
    converter = _StubConverter();
    usecase = inView(_FakeViewScope());
    when(() => walletFreeze.getAllFrozen()).thenAnswer((_) async => []);
  });

  void givenLabels(List<LabelEntity> labels) =>
      when(() => repository.withAll<Result<String, LabelFailure>>(any()))
          .thenAnswer(
            (invocation) async => Ok(
              await (invocation.positionalArguments.single
                  as Future<Result<String, LabelFailure>> Function(
                    List<LabelEntity>,
                  ))(labels),
            ),
          );

  test('returns the serialized labels', () async {
    givenLabels([]);

    final result = await usecase.call(LabelFormat.bip329);

    expect((result as Ok<String, LabelFailure>).value, '{"type":"tx"}');
  });

  test('a failed read becomes a typed failure carrying no reason: the reason '
      "quotes the user's own label text", () async {
    when(() => repository.withAll<Result<String, LabelFailure>>(any()))
        .thenAnswer((_) async => const Err(LabelUnexpectedFailure()));

    final result = await usecase.call(LabelFormat.bip329);

    switch (result) {
      case Ok():
        fail('a failed read must not be reported as an export');
      case Err(:final failure):
        expect(failure, isA<LabelsExportFailure>());
        expect(failure.logMessage, isNull);
        expect(failure.toString(), isNot(contains('Alice Smith')));
    }
  });

  test('a programmer error propagates from the freeze read', () async {
    givenLabels([]);
    when(() => walletFreeze.getAllFrozen()).thenThrow(StateError('bug'));

    await expectLater(
      usecase.call(LabelFormat.bip329),
      throwsA(isA<StateError>()),
    );
  });

  test('a failed freeze read is also contained', () async {
    givenLabels([]);
    when(() => walletFreeze.getAllFrozen()).thenThrow(Exception('boom'));

    final result = await usecase.call(LabelFormat.bip329);

    expect(result, isA<Err<String, LabelFailure>>());
  });

  group('freezes in a view', () {
    const visible = (walletId: 'visible', txId: 'aa', vout: 0);
    const alsoVisible = (walletId: 'visible', txId: 'bb', vout: 1);
    const hidden = (walletId: 'hidden', txId: 'cc', vout: 2);

    setUp(() {
      givenLabels([]);
      when(() => walletFreeze.getAllFrozen())
          .thenAnswer((_) async => [visible, hidden, alsoVisible]);
    });

    test('exports only the freezes of wallets the view holds', () async {
      final view = _FakeViewScope(held: {'visible'});

      final result = await inView(view).call(LabelFormat.bip329);

      expect(result, isA<Ok<String, LabelFailure>>());
      expect(converter.exportedFrozen, [visible, alsoVisible]);
      expect(view.asked, ['visible', 'hidden'], reason: 'one read per wallet');
    });

    test('a view holding every wallet exports every freeze', () async {
      final result = await inView(_FakeViewScope()).call(LabelFormat.bip329);

      expect(result, isA<Ok<String, LabelFailure>>());
      expect(converter.exportedFrozen, [visible, hidden, alsoVisible]);
    });

    test('an unreadable view fails the export instead of dropping '
        'freezes', () async {
      final result = await inView(_FakeViewScope(broken: true))
          .call(LabelFormat.bip329);

      expect(result, isA<Err<String, LabelFailure>>());
      expect(
        (result as Err<String, LabelFailure>).failure,
        isA<LabelsExportFailure>(),
      );
      expect(converter.exportedFrozen, isNull);
    });
  });

  group('a view switch during the export', () {
    test('refuses an export without frozen coins', () async {
      final view = _FakeViewScope();
      when(() => repository.withAll<Result<String, LabelFailure>>(any()))
          .thenAnswer((_) async {
            view.switchView();
            return const Ok(Ok(''));
          });

      final result = await inView(view).call(LabelFormat.bip329);

      expect(
        (result as Err<String, LabelFailure>).failure,
        isA<LabelsExportFailure>(),
      );
    });

    test('refuses freezes authorized in the previous view', () async {
      final view = _FakeViewScope();
      givenLabels([]);
      when(() => walletFreeze.getAllFrozen()).thenAnswer((_) async {
        view.switchView();
        return [(walletId: 'w', txId: 'aa', vout: 0)];
      });

      final result = await inView(view).call(LabelFormat.bip329);

      expect(result, isA<Err<String, LabelFailure>>());
    });

    test('no open view refuses before reading labels', () async {
      final result = await inView(_FakeViewScope(unreadable: true))
          .call(LabelFormat.bip329);

      expect(result, isA<Err<String, LabelFailure>>());
      verifyNever(
        () => repository.withAll<Result<String, LabelFailure>>(any()),
      );
    });
  });
}
