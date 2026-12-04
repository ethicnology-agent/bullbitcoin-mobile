import '../domain/domain.dart';
import '../public/custody_ports.dart';
import 'boundary.dart';

Future<SecretFailure?> walletDependencyVeto(
  ViewWalletDependencies? dependencies,
  Set<String> visible,
  Set<String> departing,
) async => switch (await dependencies?.call(visible, departing) ??
    CustodyHold.unknown) {
  CustodyHold.none => null,
  CustodyHold.held => secretInUseFailure,
  CustodyHold.unknown => walletDependenciesUnavailableFailure,
};
