import '../data/exchange_api_key_mapper.dart';
import '../data/storage/exchange_credential_storage.dart';
import '../domain/exchange_basic_auth.dart';

/// Scenario storage for tests. Override a method to delay or refuse it.
class InMemoryExchangeCredentialStorage implements ExchangeCredentialStorage {
  /// Stored records by environment name, `mainnet` or `testnet`.
  final entries = <String, String>{};
  final _accountHistory = <String, Set<String>>{};
  final _unattributedHistory = <String>{};

  /// Outcomes served by [readApiKeyRecord], in order, before [entries]: a
  /// `String?` is returned as is and an [Exception] is thrown.
  final scripted = <Object?>[];

  /// Outcomes raised by [writeApiKeyRecord], in order. One entry is consumed
  /// per call; a non-exception entry lets the call succeed.
  final scriptedWrites = <Object?>[];

  /// The environment of every read, in order.
  final readKeys = <String>[];
  String? username;
  String? password;
  bool closed = false;

  @override
  Future<String?> readApiKeyRecord({required bool isTestnet}) async {
    final key = _name(isTestnet);
    readKeys.add(key);
    if (scripted.isNotEmpty) {
      final next = scripted.removeAt(0);
      if (next is Exception) throw next;
      return next as String?;
    }
    return entries[key];
  }

  @override
  Future<ExchangeCustodyCredential> readCustodyApiKeyRecord({
    required bool isTestnet,
  }) async {
    final environment = _name(isTestnet);
    final record = await readApiKeyRecord(isTestnet: isTestnet);
    final userId = ExchangeApiKeyMapper.readUserId(record);
    return (
      record: record,
      accountIds: {...?_accountHistory[environment], ?userId},
      hasUnattributedHistory:
          _unattributedHistory.contains(environment) ||
          (record != null && userId == null),
    );
  }

  @override
  Future<void> writeApiKeyRecord(
    String? record, {
    required bool isTestnet,
  }) async {
    if (scriptedWrites.isNotEmpty) {
      final next = scriptedWrites.removeAt(0);
      if (next is Exception) throw next;
    }
    final key = _name(isTestnet);
    for (final stored in [entries[key], record].nonNulls) {
      final userId = ExchangeApiKeyMapper.readUserId(stored);
      if (userId == null) {
        _unattributedHistory.add(key);
      } else {
        (_accountHistory[key] ??= {}).add(userId);
      }
    }
    if (record == null) {
      entries.remove(key);
    } else {
      entries[key] = record;
    }
  }

  @override
  Future<ExchangeBasicAuthValues> readBasicAuth() async =>
      (username: username, password: password);

  @override
  Future<void> writeBasicAuth({String? username, String? password}) async {
    this.username = username;
    this.password = password;
  }

  @override
  Future<void> close() async {
    closed = true;
  }

  static String _name(bool isTestnet) => isTestnet ? 'testnet' : 'mainnet';
}
