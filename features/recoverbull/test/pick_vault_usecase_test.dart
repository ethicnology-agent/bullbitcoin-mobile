import 'dart:convert';
import 'dart:typed_data';

import 'package:bull_recoverbull/src/domain/entities/encrypted_vault.dart';
import 'package:bull_recoverbull/src/domain/recoverbull_failure.dart';
import 'package:bull_recoverbull/src/domain/usecases/pick_vault_usecase.dart';
import 'package:file_system/file_system.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:primitives/primitives.dart';

void main() {
  test('a malformed version 2 file returns an invalid vault failure', () async {
    final result = await PickVaultUsecase(_Files()).execute();

    expect(
      result,
      isA<Err<EncryptedVault, RecoverBullFailure>>().having(
        (result) => result.failure,
        'failure',
        isA<VaultInvalidFailure>(),
      ),
    );
  });
}

final class _Document extends Fake implements PickedDocument {
  @override
  String get path => 'backup.json';
}

final class _Files extends Fake implements FileSystem {
  @override
  Future<Result<PickedDocument?, FileSystemFailure>> pick({
    List<String> allowedExtensions = const [],
  }) async => Ok(_Document());

  @override
  Future<Result<Uint8List, FileSystemFailure>> read(
    PickedDocument document, {
    required int maxBytes,
  }) async => Ok(Uint8List.fromList(utf8.encode('{"version":2}')));
}
