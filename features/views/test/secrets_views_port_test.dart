import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/secrets.dart';
import 'package:views/src/data/secrets_views_port.dart' show viewsFailureOf;
import 'package:views/src/domain/views_failure.dart';

void main() {
  test('every refusal of a proposed PIN maps to the same neutral failure', () {
    for (final failure in const <SecretFailure>[
      PinTooShortFailure(),
      PinTooLongFailure(),
      PinRejectedFailure(),
    ]) {
      expect(
        viewsFailureOf(failure),
        isA<ViewsPinRefusedFailure>(),
        reason: '${failure.runtimeType}',
      );
    }
  });

  test('a cooldown keeps its wait and nothing else', () {
    final failure = viewsFailureOf(
      const PinCooldownFailure(Duration(seconds: 240)),
    );
    expect(
      (failure as ViewsPinCooldownFailure).remaining,
      const Duration(seconds: 240),
    );
  });

  test('a backup refusal keeps exactly the listed seeds', () {
    final seed = Fingerprint('a3f291c0');
    final failure = viewsFailureOf(BackupRequiredFailure([seed]));
    expect((failure as ViewsBackupRequiredFailure).missing, [seed]);
  });

  test('a storage fault stays a visible, generic failure', () {
    for (final failure in const <SecretFailure>[
      BackupStateUnavailableFailure(),
      StoreSecretFailure(),
      FirstPinRequiredFailure(),
    ]) {
      expect(
        viewsFailureOf(failure),
        isA<ViewsUnexpectedFailure>(),
        reason: '${failure.runtimeType}',
      );
    }
  });

  test('view refusals keep their meaning', () {
    expect(
      viewsFailureOf(const LastViewFailure()),
      isA<ViewsLastViewFailure>(),
    );
    expect(viewsFailureOf(const ViewInUseFailure()), isA<ViewsInUseFailure>());
    expect(
      viewsFailureOf(const InvalidViewNameFailure()),
      isA<ViewsInvalidNameFailure>(),
    );
    expect(
      viewsFailureOf(const ViewNotOpenFailure()),
      isA<ViewsUnavailableFailure>(),
    );
  });

  test('a custody hold on a view keeps a generic failure', () {
    expect(
      viewsFailureOf(const SecretInUseFailure()),
      isA<ViewsUnexpectedFailure>(),
    );
  });
}
