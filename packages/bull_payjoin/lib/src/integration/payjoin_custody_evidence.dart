import 'package:primitives/primitives.dart';

import '../domain/payjoin_failure.dart';
import '../public/payjoin_roles.dart';

extension PayjoinCustodyEvidence on PayjoinSessions {
  Future<Result<bool, PayjoinFailure>> hasWalletDeletionDependency(
    Set<String> walletIds,
  ) async => switch (await walletDeletionHold(walletIds)) {
    PayjoinWalletHold.held => const Ok(true),
    PayjoinWalletHold.none => const Ok(false),
    PayjoinWalletHold.unknown => const Err(PayjoinUnavailableFailure()),
  };
}
