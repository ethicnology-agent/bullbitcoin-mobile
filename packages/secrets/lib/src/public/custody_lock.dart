import 'package:synchronized/synchronized.dart';

/// The one foreground custody writer.
///
/// Every command that adds or removes a custody holder (import and wallet
/// registration, wallet removal, seed release, view administration) and every
/// physical deletion runs inside [run], one at a time, so a cleanup never
/// interleaves with an import of what it deletes. Each command still re-reads
/// the session, views, memberships and intents inside its own write
/// transaction, and again after taking an admission below.
///
/// Lock order, outermost first; a holder never takes an earlier one:
/// 1. [CustodyLock];
/// 2. the parent custody admission of one seed (`ParentCustodyAdmissionPort`);
/// 3. the native writer lock of one wallet store;
/// 4. a Secrets database write transaction, never held across 2 or 3.
///
/// Reentrant within the zone that holds it: a command may call another one.
/// Background isolates never take it: they neither add holders nor delete.
abstract final class CustodyLock {
  static final _lock = Lock(reentrant: true);

  /// Runs [command] alone among custody commands of this process.
  static Future<T> run<T>(Future<T> Function() command) =>
      _lock.synchronized(command);
}
