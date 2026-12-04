import 'package:meta/meta.dart';
import 'package:primitives/primitives.dart';

import 'entities/backup_monitoring.dart';
import 'recoverbull_failure.dart';

/// The wallet view open in the foreground session, as backups need it.
abstract interface class RecoverBullViewScope {
  /// The view open now, captured for one operation. Fails when no view is
  /// open or the session cannot be read.
  @useResult
  Future<Result<RecoverBullView, RecoverBullFailure>> current();

  /// Fires on every lock and view switch, so a published projection is
  /// recomputed for the view now open.
  Stream<void> get changes;
}

/// One open view, valid until the session is locked or switched.
///
/// `Ok(false)` hides the subject as if it did not exist; an unreadable view is
/// an `Err` and becomes a visible generic failure, never an empty answer.
abstract interface class RecoverBullView {
  /// Whether this view is still the one open. A lock or a switch makes it
  /// false for good; work started under it then stops before any write.
  bool get isCurrent;

  /// Whether this view holds the seed [fingerprint].
  @useResult
  Future<Result<bool, RecoverBullFailure>> holdsSeed(Fingerprint fingerprint);

  /// Whether every backup of the installation belongs to this view, so a
  /// backup whose seed cannot be established before it is shown (a Google
  /// Drive listing, a vault only discovered on Drive) may be shown or deleted.
  ///
  /// When false, callers present the refusal as an ordinary unavailable state.
  @useResult
  Future<Result<bool, RecoverBullFailure>> holdsWholeInstallation();
}

/// One-shot questions answered by the view open at the time of the call.
extension CurrentView on RecoverBullViewScope {
  Future<Result<bool, RecoverBullFailure>> holdsSeed(
    Fingerprint fingerprint,
  ) async => switch (await current()) {
    Ok(:final value) => await value.holdsSeed(fingerprint),
    Err(:final failure) => Err(failure),
  };

  Future<Result<bool, RecoverBullFailure>> holdsWholeInstallation() async =>
      switch (await current()) {
        Ok(:final value) => await value.holdsWholeInstallation(),
        Err(:final failure) => Err(failure),
      };
}

extension HeldSeed on RecoverBullView {
  /// Whether the view holds [fingerprint], read as an absent seed when not:
  /// `Ok(true)`, a [VaultWalletMissingFailure], or the storage failure.
  Future<Result<void, RecoverBullFailure>> requireSeed(
    Fingerprint fingerprint,
  ) async => switch (await holdsSeed(fingerprint)) {
    Ok(value: true) => const Ok(null),
    Ok(value: false) => const Err(VaultWalletMissingFailure()),
    Err(:final failure) => Err(failure),
  };

  /// [result] when this view is still open, otherwise a context change: a
  /// result is never delivered to a session other than the one it began in.
  Result<T, RecoverBullFailure> deliver<T>(
    Result<T, RecoverBullFailure> result,
  ) => isCurrent ? result : const Err(VaultContextChangedFailure());
}

extension UnattributedBackups on RecoverBullViewScope {
  /// The open view, captured for an operation that could expose or remove a
  /// backup of another view, when that view holds every backup. Callers
  /// recheck [RecoverBullView.isCurrent] before delivering anything.
  ///
  /// Otherwise the refusal is the ordinary unavailable failure, so it reads
  /// like any other Drive outage.
  Future<Result<RecoverBullView, RecoverBullFailure>> viewHoldingAll() async {
    final RecoverBullView view;
    switch (await current()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        view = value;
    }
    return switch (await view.holdsWholeInstallation()) {
      Ok(value: true) => Ok(view),
      Ok(value: false) => const Err(RecoverBullUnexpectedFailure()),
      Err(:final failure) => Err(failure),
    };
  }
}

extension VisibleMonitoring on RecoverBullViewScope {
  /// The coverage and alerts the view open now may see; see
  /// [ViewMonitoring.visibleMonitoring].
  Future<Result<BackupMonitoring, RecoverBullFailure>> visibleMonitoring(
    AttributedBackupMonitoring reading,
  ) async => switch (await current()) {
    Err(:final failure) => Err(failure),
    Ok(:final value) => await value.visibleMonitoring(reading),
  };
}

extension ViewMonitoring on RecoverBullView {
  /// The coverage and alerts of the vaults whose seeds this view holds; a
  /// vault naming no seed shows only when the view holds every backup.
  Future<Result<BackupMonitoring, RecoverBullFailure>> visibleMonitoring(
    AttributedBackupMonitoring reading,
  ) async {
    switch (await holdsWholeInstallation()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: true):
        return deliver(Ok(reading.wholeInstallation));
      case Ok(value: false):
    }
    final held = <Fingerprint>{};
    for (final owner in reading.owners) {
      switch (await holdsSeed(owner)) {
        case Err(:final failure):
          return Err(failure);
        case Ok(value: true):
          held.add(owner);
        case Ok(value: false):
      }
    }
    // Answers given by a view closed meanwhile are never published; the
    // switch itself triggers a new projection.
    return deliver(Ok(reading.heldBy(held)));
  }
}
