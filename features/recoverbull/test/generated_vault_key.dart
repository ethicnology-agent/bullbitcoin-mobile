import 'package:convert/convert.dart' as convert;
import 'package:recoverbull/recoverbull.dart' show generateRandomBytes;
import 'package:secrets/secrets.dart' show VaultKey;

VaultKey generatedVaultKey() =>
    VaultKey(convert.hex.encode(generateRandomBytes()));
