import 'package:secrets/storage.dart' show InstallationWideStores;

/// Installation-wide stores answering [off], as a fixed test double.
final class FixedInstallationWideStores implements InstallationWideStores {
  final bool _off;

  const FixedInstallationWideStores({this._off = false});

  @override
  Future<bool> off() async => _off;
}
