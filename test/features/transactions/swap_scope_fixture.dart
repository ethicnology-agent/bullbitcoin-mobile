import 'package:mocktail/mocktail.dart';
import 'package:secrets/secrets.dart' show WalletInventory;
import 'package:secrets/storage.dart' show InstallationWideStores;
import 'package:transactions/testing.dart';

class _NoInventory extends Mock implements WalletInventory {}

final class _StoresOn implements InstallationWideStores {
  const _StoresOn();

  @override
  Future<bool> off() async => false;

  @override
  Stream<bool> get changes => const Stream.empty();
}

/// The swap scope of an installation without a PIN: every swap is shown.
final unscopedSwaps = CheckSwapOpenedUsecase(_NoInventory(), const _StoresOn());
