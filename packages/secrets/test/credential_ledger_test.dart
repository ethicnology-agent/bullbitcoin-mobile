import 'package:flutter_test/flutter_test.dart';
import 'package:secrets/src/data/credential_ledger.dart';

/// The counter decision of one unlock, apart from the derivations.
void main() {
  test('a miss charges every compared credential and nothing else', () {
    final outcome = CredentialLedger.unlockOutcome(
      compared: {'a', 'b'},
      matched: {},
      listings: {},
    );
    expect(outcome.charged, {'a', 'b'});
    expect(outcome.forgiven, isEmpty);
    expect(outcome.unlisted, isEmpty);
  });

  test('a listed credential that also matches is unlisted without a charge, '
      'a listed one that does not is charged once, a cooling one stays', () {
    final outcome = CredentialLedger.unlockOutcome(
      compared: {'a', 'b', 'r', 's'},
      matched: {'r', 's', 'a'},
      listings: {
        'r': {'a', 'b', 'cooling'},
        's': {'b'},
      },
    );
    expect(outcome.charged, {'b'}, reason: 'C1 for a, C2 for b');
    expect(outcome.forgiven, {'r', 's', 'a'});
    expect(outcome.unlisted, {('r', 'a'), ('r', 'b'), ('s', 'b')});
  });
}
