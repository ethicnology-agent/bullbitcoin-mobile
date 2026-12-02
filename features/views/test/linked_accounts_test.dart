import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:views/src/domain/entities/linked_account.dart';
import 'package:views/src/domain/entities/wallet_unit.dart';
import 'package:views/src/domain/usecases/list_wallet_units_usecase.dart';
import 'package:views/src/domain/views_failure.dart';

import 'support/fake_views_port.dart';

const _silent = LinkedAccountKind.silentPayments;
const _ark = LinkedAccountKind.ark;

void main() {
  Future<List<WalletUnit>> units(
    FakeViewsPort port,
    List<LinkedAccount> linked,
  ) async {
    final result = await ListWalletUnitsUsecase(
      port,
      seedSources(linked),
    ).execute();
    return (result as Ok<List<WalletUnit>, ViewsFailure>).value;
  }

  List<LinkedAccountKind> kindsOf(WalletUnit unit) => switch (unit) {
    SeedUnit(:final linked) => [for (final a in linked) a.kind],
    WatchOnlyUnit() => const [],
  };

  test('Silent Payments and Ark accounts go under the seed they derive '
      'from', () async {
    final listed = await units(FakeViewsPort(), [
      LinkedAccount(parent: seedA, kind: _silent),
      LinkedAccount(parent: seedA, kind: _ark),
      LinkedAccount(parent: seedB, kind: _ark),
    ]);
    expect(listed.map(kindsOf), [
      [_silent, _ark],
      [_ark],
      <LinkedAccountKind>[],
    ]);
    expect(listed.length, 3);
  });

  test('an account of a seed this view does not hold is not shown', () async {
    final listed = await units(FakeViewsPort(), [
      LinkedAccount(parent: Fingerprint('0badc0de'), kind: _silent),
    ]);
    expect(listed.expand(kindsOf), isEmpty);
  });

  test('none is shown once the views have a PIN, and the host is not even '
      'asked', () async {
    var asked = false;
    final result = await ListWalletUnitsUsecase(
      FakeViewsPort(protected: true),
      {
        _silent: () {
          asked = true;
          return () async => Ok([seedA]);
        },
      },
    ).execute();
    final listed = (result as Ok<List<WalletUnit>, ViewsFailure>).value;
    expect(listed.expand(kindsOf), isEmpty);
    expect(asked, isFalse);
  });

  test('several Ark accounts of one seed are one row', () async {
    final listed = await units(FakeViewsPort(), [
      LinkedAccount(parent: seedB, kind: _ark),
      LinkedAccount(parent: seedB, kind: _ark),
    ]);
    expect(kindsOf(listed[1]), [_ark]);
  });

  test('a feature not mounted, or whose read fails, adds nothing; the '
      'others still show', () async {
    final result = await ListWalletUnitsUsecase(FakeViewsPort(), {
      _silent: () => null,
      _ark: () =>
          () async => const Err(_Unavailable()),
    }).execute();
    expect(
      (result as Ok<List<WalletUnit>, ViewsFailure>).value.expand(kindsOf),
      isEmpty,
    );
    final mixed = await ListWalletUnitsUsecase(FakeViewsPort(), {
      _silent: () =>
          () async => Ok([seedA]),
      _ark: () =>
          () async => const Err(_Unavailable()),
    }).execute();
    expect(
      (mixed as Ok<List<WalletUnit>, ViewsFailure>).value.expand(kindsOf),
      [_silent],
    );
  });

  test('a host that lists nothing, or no host, adds nothing', () async {
    expect((await units(FakeViewsPort(), const [])).expand(kindsOf), isEmpty);
    final result = await ListWalletUnitsUsecase(FakeViewsPort()).execute();
    expect(
      (result as Ok<List<WalletUnit>, ViewsFailure>).value.expand(kindsOf),
      isEmpty,
    );
  });
}

final class _Unavailable extends Failure {
  const _Unavailable() : super('unavailable');
}
