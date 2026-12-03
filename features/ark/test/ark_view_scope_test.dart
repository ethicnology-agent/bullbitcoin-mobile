import 'dart:async';

import 'package:ark/ark.dart';
import 'package:bull_ark/src/data/create_ark_facade.dart';
import 'package:bull_ark/src/data/view_scoped_ark.dart';
import 'package:bull_ark/bull_ark.dart';
import 'package:bull_ark/src/domain/usecases/load_ark_settings_usecase.dart';
import 'package:bull_ark/testing.dart';
import 'package:primitives/primitives.dart';
import 'package:test/test.dart';

import 'ark_enabled_accounts_test.dart' show Registry, config;
import 'ark_operations_test.dart'
    show Preferences, Provisioner, account, quote, snapshot;
import 'ark_settings_flow_test.dart' show Selection;
import 'fake_ark_board_funding.dart';
import 'fake_ark_client.dart';

Matcher refused<T>(Matcher failure) =>
    isA<Err<T, ArkFailure>>().having((r) => r.failure, 'failure', failure);

final other = ArkAccountId(
  parent: Fingerprint('44556677'),
  network: BitcoinNetwork.regtest,
  serverIdentity: 'https://ark.second.tech',
);

void main() {
  late FakeArkClient client;
  late FakeArkViewScope scope;
  late Registry registry;
  late ArkFacade facade;

  setUp(() {
    client = FakeArkClient()
      ..snapshot = Ok(snapshot(account()))
      ..quoted = Ok(quote(account()));
    scope = FakeArkViewScope();
    registry = Registry()..inventory = Ok([config(account()), config(other)]);
    facade = createArkFacade(
      client: client,
      preferences: Preferences(),
      provisioning: Provisioner(),
      boardFunding: FakeArkBoardFunding(),
      viewScope: scope,
      registry: registry,
    );
  });

  group('lists', () {
    test('only accounts whose seed the view holds are listed', () async {
      scope.held = {account().parent};

      expect(
        await facade.listEnabledAccounts(BitcoinNetwork.regtest),
        isA<Ok<List<ArkAccountId>, ArkFailure>>().having(
          (r) => r.value,
          'accounts',
          [account()],
        ),
      );
    });

    test('an unreadable scope fails, never an empty list', () async {
      scope.failure = const ArkFeatureStorageFailure();

      expect(
        await facade.listEnabledAccounts(BitcoinNetwork.regtest),
        refused<List<ArkAccountId>>(isA<ArkFeatureStorageFailure>()),
      );
    });
  });

  group('selection', () {
    LoadArkSettingsUsecase load(Selection selection) =>
        LoadArkSettingsUsecase(selection, Preferences(), scope);

    test('a hidden selection is unavailable, never replaced', () async {
      final selection = Selection();
      scope.held = {other.parent};

      final result = await load(selection).execute();

      expect(result, refused<ArkSettings>(isA<ArkServiceUnavailableFailure>()));
      expect(scope.asked, [selection.current.id.parent]);
    });

    test('an unreadable scope is a visible failure', () async {
      scope.failure = const ArkFeatureStorageFailure();

      expect(
        await load(Selection()).execute(),
        refused<ArkSettings>(isA<ArkFeatureStorageFailure>()),
      );
    });

    test('a held selection loads as before', () async {
      expect(
        await load(Selection()).execute(),
        isA<Ok<ArkSettings, ArkFailure>>(),
      );
    });
  });

  group('commands', () {
    test(
      'every command on a hidden account is refused before Ark runs',
      () async {
        scope.held = {other.parent};
        final id = account();

        expect(
          await facade.read(id),
          refused<ArkSnapshot>(isA<ArkServiceUnavailableFailure>()),
        );
        expect(
          await facade.synchronize(id, renew: false),
          refused<ArkPassOutcome>(isA<ArkServiceUnavailableFailure>()),
        );
        expect(
          await facade.quote(id, ArkQuoteRequest.renewal(ids: const ['v'])),
          refused<ArkReview>(isA<ArkServiceUnavailableFailure>()),
        );
        expect(
          await facade.receive(id, ArkReceiveRequest.arkAddress()),
          refused<ArkReceiveDestination>(isA<ArkServiceUnavailableFailure>()),
        );
        expect(
          await facade.isEnabled(id),
          refused<bool>(isA<ArkServiceUnavailableFailure>()),
        );
        expect(
          await facade.setEnabled(id, false),
          refused<void>(isA<ArkServiceUnavailableFailure>()),
        );
        expect(
          await facade.reviewBoard(id, 'board'),
          refused<ArkBoardReview>(isA<ArkServiceUnavailableFailure>()),
        );
        expect(
          await facade.reviewClaimRecovery(id, 'claim'),
          refused<ArkClaimRecoveryReview>(isA<ArkServiceUnavailableFailure>()),
        );
        expect(
          await facade.enable(config(id), privacyDisclosureAccepted: true),
          refused<ArkSnapshot>(isA<ArkServiceUnavailableFailure>()),
        );
        expect(client.calls, isEmpty);
      },
    );

    test('a command is admitted again after a view switch', () async {
      expect(await facade.read(account()), isA<Ok<ArkSnapshot, ArkFailure>>());

      scope.held = {other.parent};

      expect(
        await facade.read(account()),
        refused<ArkSnapshot>(isA<ArkServiceUnavailableFailure>()),
      );
      expect(client.calls, ['read']);
    });

    test(
      'an unreadable scope refuses the command as a storage failure',
      () async {
        scope.failure = const ArkFeatureStorageFailure();

        expect(
          await facade.read(account()),
          refused<ArkSnapshot>(isA<ArkFeatureStorageFailure>()),
        );
        expect(client.calls, isEmpty);
      },
    );
  });

  group('streams', () {
    test('a stream ends with a refusal once the view stops holding '
        'its seed', () async {
      final source = StreamController<Result<ArkSnapshot, ArkWalletFailure>>();
      addTearDown(source.close);
      client.changes = source.stream;
      final events = <Result<ArkSnapshot, ArkFailure>>[];
      final done = Completer<void>();
      facade.watch(account()).listen(events.add, onDone: done.complete);

      source.add(Ok(snapshot(account())));
      await pumpEventQueue();
      scope.held = {other.parent};
      source.add(Ok(snapshot(account())));
      await done.future;

      expect(events, hasLength(2));
      expect(events.first, isA<Ok<ArkSnapshot, ArkFailure>>());
      expect(
        events.last,
        refused<ArkSnapshot>(isA<ArkServiceUnavailableFailure>()),
      );
    });

    test('a hidden account streams nothing but its refusal', () async {
      scope.held = const {};

      expect(await facade.watch(account()).toList(), [
        refused<ArkSnapshot>(isA<ArkServiceUnavailableFailure>()),
      ]);
    });
  });

  group('board funding', () {
    test('a hidden account prepares and confirms no Board', () async {
      final funding = FakeArkBoardFunding();
      final scoped = ViewScopedArkBoardFunding(funding, scope);
      scope.held = const {};

      expect(
        await scoped.prepare(config(account()), Sats.fromInt(1000)),
        refused<ArkBoardPreparation>(isA<ArkServiceUnavailableFailure>()),
      );
      expect(
        await scoped.confirm(account(), 'board', 'binding'),
        refused<ArkOperation>(isA<ArkServiceUnavailableFailure>()),
      );
    });
  });
}
