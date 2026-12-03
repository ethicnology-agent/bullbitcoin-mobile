/// The foreground's Ark accounts as the active view sees them: every command
/// and every stream event on an account is admitted again through
/// [ArkViewScope] just before it runs, so a lock or a view switch stops it.
/// Background maintenance never uses these: it keeps every account.
library;

import 'package:ark/ark.dart';
import 'package:primitives/primitives.dart';

import '../domain/ark_board_funding_port.dart';
import '../domain/ark_display_data_port.dart';
import '../domain/ark_exit_destination_port.dart';
import '../domain/ark_view_scope.dart';
import '../domain/repositories/ark_preferences_repository.dart';
import '../domain/repositories/ark_repository.dart';

Future<Result<T, ArkFailure>> _admitted<T>(
  ArkViewScope scope,
  ArkAccountId account,
  Future<Result<T, ArkFailure>> Function(ArkViewAdmission admission) run,
) async {
  final ArkViewAdmission admission;
  switch (await admitArkAccount(scope, account)) {
    case Err(:final failure):
      return Err(failure);
    case Ok(:final value):
      admission = value;
  }
  final result = await run(admission);
  // A lock or a view switch while it ran: its result is stale, never shown.
  if (!await admission.isCurrent()) {
    return const Err(ArkServiceUnavailableFailure());
  }
  return result;
}

/// Ends with the refusal when the admitting session ends or stops holding
/// [account]; each event is checked before it is published.
Stream<Result<T, ArkFailure>> _watchAdmitted<T>(
  ArkViewScope scope,
  ArkAccountId account,
  Stream<Result<T, ArkFailure>> Function() source,
) async* {
  final ArkViewAdmission admission;
  switch (await admitArkAccount(scope, account)) {
    case Err(:final failure):
      yield Err(failure);
      return;
    case Ok(:final value):
      admission = value;
  }
  await for (final event in source()) {
    if (!await admission.isCurrent()) {
      yield const Err(ArkServiceUnavailableFailure());
      return;
    }
    yield event;
  }
}

final class ViewScopedArkRepository implements ArkRepository {
  final ArkRepository _repository;
  final ArkViewScope _scope;

  const ViewScopedArkRepository(this._repository, this._scope);

  @override
  Future<Result<ArkSnapshot, ArkFailure>> create(ArkAccountConfig config) =>
      _admitted(_scope, config.id, (_) => _repository.create(config));

  @override
  Future<Result<ArkSnapshot, ArkFailure>> read(ArkAccountId account) =>
      _admitted(_scope, account, (_) => _repository.read(account));

  @override
  Stream<Result<ArkSnapshot, ArkFailure>> watch(ArkAccountId account) =>
      _watchAdmitted(_scope, account, () => _repository.watch(account));

  @override
  Future<Result<ArkPassOutcome, ArkFailure>> synchronize(
    ArkAccountId account, {
    required bool renew,
  }) => _admitted(
    _scope,
    account,
    (_) => _repository.synchronize(account, renew: renew),
  );

  @override
  Future<Result<ArkQuote, ArkFailure>> quote(
    ArkAccountId account,
    ArkQuoteRequest request,
  ) => _admitted(_scope, account, (_) => _repository.quote(account, request));

  @override
  Future<Result<ArkOperation, ArkFailure>> submit(
    ArkAccountId account,
    ArkSubmission submission,
  ) => _admitted(
    _scope,
    account,
    (_) => _repository.submit(account, submission),
  );

  @override
  Future<Result<ArkOperation?, ArkFailure>> progressStartedExits(
    ArkAccountId account,
  ) => _admitted(
    _scope,
    account,
    (_) => _repository.progressStartedExits(account),
  );

  @override
  Future<Result<List<ArkOperation>, ArkFailure>> claimAuthorized(
    ArkAccountId account,
  ) => _admitted(_scope, account, (_) => _repository.claimAuthorized(account));

  @override
  Future<Result<ArkReceiveDestination, ArkFailure>> receive(
    ArkAccountId account,
    ArkReceiveRequest request,
  ) => _admitted(_scope, account, (_) => _repository.receive(account, request));

  @override
  Future<Result<DateTime, ArkFailure>> nextRound(ArkAccountId account) =>
      _admitted(_scope, account, (_) => _repository.nextRound(account));
}

final class ViewScopedArkPreferences implements ArkPreferencesRepository {
  final ArkPreferencesRepository _preferences;
  final ArkViewScope _scope;

  const ViewScopedArkPreferences(this._preferences, this._scope);

  @override
  Future<Result<bool, ArkFailure>> isEnabled(ArkAccountId account) =>
      _admitted(_scope, account, (_) => _preferences.isEnabled(account));

  @override
  Future<Result<void, ArkFailure>> setEnabled(
    ArkAccountId account,
    bool enabled,
  ) => _admitted(
    _scope,
    account,
    (_) => _preferences.setEnabled(account, enabled),
  );
}

/// Keeps the transfer capability of the funding it scopes: without it, a
/// transfer Board is unavailable, as it was before.
final class ViewScopedArkBoardFunding implements ArkTransferBoardFundingPort {
  final ArkBoardFundingPort _funding;
  final ArkViewScope _scope;

  const ViewScopedArkBoardFunding(this._funding, this._scope);

  @override
  Future<Result<ArkBoardPreparation, ArkFailure>> prepare(
    ArkAccountConfig config,
    Sats amount,
  ) => _admitted(_scope, config.id, (_) => _funding.prepare(config, amount));

  @override
  Future<Result<ArkBoardPreparation, ArkFailure>> prepareFrom(
    ArkAccountConfig config,
    Sats amount, {
    required String sourceWalletId,
  }) => _admitted(_scope, config.id, (_) async {
    final funding = _funding;
    if (funding is! ArkTransferBoardFundingPort) {
      return const Err(ArkServiceUnavailableFailure());
    }
    return funding.prepareFrom(config, amount, sourceWalletId: sourceWalletId);
  });

  @override
  Future<Result<ArkBoardPreparation, ArkFailure>> readPrepared(
    ArkAccountId account,
    String operationId,
  ) => _admitted(
    _scope,
    account,
    (_) => _funding.readPrepared(account, operationId),
  );

  @override
  Future<Result<ArkOperation, ArkFailure>> confirm(
    ArkAccountId account,
    String operationId,
    String reviewBinding, {
    Future<bool> Function()? stillAdmitted,
  }) => _admitted(
    _scope,
    account,
    (admission) => _funding.confirm(
      account,
      operationId,
      reviewBinding,
      // Bound to the session that confirmed, asked again before signing.
      stillAdmitted: () async =>
          await admission.isCurrent() &&
          (stillAdmitted == null || await stillAdmitted()),
    ),
  );
}

final class ViewScopedArkDisplayData implements ArkDisplayDataPort {
  final ArkDisplayDataPort _display;
  final ArkViewScope _scope;

  const ViewScopedArkDisplayData(this._display, this._scope);

  /// Stops at the first change once the view no longer holds [account].
  @override
  Stream<void> changes(ArkAccountId account) => _watchAdmitted<void>(
    _scope,
    account,
    () => _display.changes(account).map((_) => const Ok(null)),
  ).takeWhile((event) => event is Ok).map<void>((_) {});

  @override
  Future<Result<ArkDisplayData, ArkFailure>> read(ArkAccountId account) =>
      _admitted(_scope, account, (_) => _display.read(account));
}

final class ViewScopedArkExitDestination implements ArkExitDestinationPort {
  final ArkExitDestinationPort _destination;
  final ArkViewScope _scope;

  const ViewScopedArkExitDestination(this._destination, this._scope);

  @override
  Future<Result<String, ArkFailure>> secureBitcoinAddress(
    ArkAccountId account,
  ) => _admitted(
    _scope,
    account,
    (_) => _destination.secureBitcoinAddress(account),
  );
}
