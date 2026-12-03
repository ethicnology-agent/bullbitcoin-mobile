import 'package:ark/ark.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

import 'ark_board_preparation.dart';
import 'ark_failure.dart';

export 'ark_board_preparation.dart';
export 'ark_failure.dart';

/// Required host funding authority, constructed by wallet-owned setup.
/// Preparation never signs. A reviewable result must come from durable facts;
/// uncertain work retains its operation and is not permission to prepare again.
abstract interface class ArkBoardFundingPort {
  /// Invalid-request, insufficient-funds and below-minimum failures guarantee
  /// refusal before journal admission. Once admission may have been attempted,
  /// return ArkSubmissionUncertainFailure with the original operation ID instead.
  @useResult
  Future<Result<ArkBoardPreparation, ArkFailure>> prepare(
    ArkAccountConfig config,
    Sats amount,
  );

  @useResult
  Future<Result<ArkBoardPreparation, ArkFailure>> readPrepared(
    ArkAccountId account,
    String operationId,
  );

  /// Resolve the original journal binding and recheck current authority before
  /// any seal/sign/broadcast. A caller's display metadata grants nothing.
  /// [stillAdmitted] is asked once, right before the signing admission: false
  /// stops the confirmation with the journal still 'prepared'. A failure
  /// between the seal and the signature (a lock refusing the seed read, an
  /// expiry) undoes the seal, so the reserved coins never stay stuck.
  @useResult
  Future<Result<ArkOperation, ArkFailure>> confirm(
    ArkAccountId account,
    String operationId,
    String reviewBinding, {
    Future<bool> Function()? stillAdmitted,
  });
}

/// Optional host capability for a transfer bound to an explicit source.
abstract interface class ArkTransferBoardFundingPort
    implements ArkBoardFundingPort {
  @useResult
  Future<Result<ArkBoardPreparation, ArkFailure>> prepareFrom(
    ArkAccountConfig config,
    Sats amount, {
    required String sourceWalletId,
  });
}
