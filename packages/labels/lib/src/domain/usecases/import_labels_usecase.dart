import 'package:bull_logger/bull_logger.dart';
import 'package:labels/src/domain/formatted_labels.dart';
import 'package:labels/src/domain/label_failure.dart';
import 'package:labels/src/domain/labels_converter_port.dart';
import 'package:labels/src/domain/labels_import_exception.dart';
import 'package:labels/src/domain/labels_repository_port.dart';
import 'package:labels/src/domain/wallet_freeze_port.dart';
import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

class ImportLabelsUsecase {
  final LabelsRepositoryPort _labelRepository;
  final LabelsConverterPort _labelConverter;
  final WalletFreezePort _walletFreeze;

  ImportLabelsUsecase({
    required this._labelRepository,
    required this._labelConverter,
    required this._walletFreeze,
  });

  /// Number of labels imported. With [importFreezes], freezes are applied
  /// after the labels committed: when they cannot be verified or written the
  /// result is [LabelsFreezesNotAppliedFailure], which says the labels were
  /// stored and the freezes were not. A freeze is coin-safety state, so its
  /// failure is never reported as a success.
  @useResult
  Future<Result<int, LabelFailure>> call(
    FormattedLabels labels, {
    bool importFreezes = false,
  }) async {
    try {
      final decoded = _labelConverter.convertFrom(labels);
      // Freeze state imported as a separate channel (never a label row). An
      // `spendable: false` adopted here becomes a durable freeze the user
      // owns; matched by outpoint, so it applies to whichever wallet holds
      // the coin. It runs after the labels commit, under the same view.
      final stored = await _labelRepository.storeAll<Result<int, LabelFailure>>(
        decoded.labels,
        then: (live) async {
          final frozen = decoded.frozen;
          try {
            if (importFreezes) await _freezeOwnedOnly(frozen, live);
          } on Exception catch (e, st) {
            // Recoverable failures only: a programmer error (Error) propagates.
            // warning, not severe: the reason can name outpoints of the user.
            log.warning(
              'Imported labels; freezes not applied',
              error: e,
              trace: st,
            );
            return Err(
              LabelsFreezesNotAppliedFailure(
                labelsStored: decoded.labels.length,
              ),
            );
          }
          return Ok(decoded.labels.length);
        },
      );
      switch (stored) {
        case Err(failure: LabelsFileInvalidEntryFailure()):
          // A structurally valid BIP-329 file whose entries carry a bad txid,
          // outpoint or xpub. Logged without the reference: it can be an xpub.
          log.warning('Labels import rejected an entry');
          return const Err(LabelsFileInvalidEntryFailure());
        case Err(failure: LabelUnexpectedFailure()):
          log.warning('Failed to import labels');
          return const Err(LabelUnexpectedFailure());
        case Err(:final failure):
          return Err(failure);
        case Ok(:final value):
          return value;
      }
    } on LabelsImportException catch (e) {
      log.warning('Labels import rejected the file: ${e.problem}');
      // The limit travels on the exception, so this layer never has to know
      //  which converter ran — or therefore which format's limit applies.
      return Err(switch (e.problem) {
        LabelsImportProblem.tooLarge => LabelsFileTooLargeFailure(
          maxBytes: e.maxBytes,
        ),
        LabelsImportProblem.unreadable => const LabelsFileUnreadableFailure(),
        LabelsImportProblem.empty => const LabelsFileEmptyFailure(),
        LabelsImportProblem.reservedName =>
          const LabelsFileReservedNameFailure(),
      });
    } on Exception catch (e, st) {
      // Recoverable failures only: a programmer error (Error) propagates.
      // warning, not severe: severe uploads to the crash reporter, and a
      // parse error over a labels file can quote the user's own notes.
      log.warning('Failed to import labels', error: e, trace: st);
      return const Err(LabelUnexpectedFailure());
    }
  }

  /// Applies imported freezes only to outpoints the attributed wallet
  /// currently owns: a labels file must never freeze coins the wallet does
  /// not hold, and unattributed records cannot be ownership-verified, so
  /// they are dropped instead of entering the global frozen set
  /// (issue #2605). The ownership checks take time: the session is asked
  /// again at the write, and a lock or view switch writes no freeze.
  Future<void> _freezeOwnedOnly(
    List<({String? walletId, String txId, int vout})> frozen,
    bool Function() isCurrent,
  ) async {
    final byWallet =
        <String, List<({String? walletId, String txId, int vout})>>{};
    for (final o in frozen) {
      final walletId = o.walletId;
      if (walletId == null || walletId.isEmpty) continue;
      (byWallet[walletId] ??= []).add(o);
    }

    final verified = <({String? walletId, String txId, int vout})>[];
    for (final entry in byWallet.entries) {
      verified.addAll(
        await _walletFreeze.ownedImportedFreezes(entry.key, entry.value),
      );
    }
    if (!isCurrent()) return;
    await _walletFreeze.freeze(verified);
  }
}
