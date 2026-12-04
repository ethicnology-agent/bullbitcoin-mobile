import 'dart:async';

import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId, ViewSummary;
import 'package:views/src/domain/entities/new_view_protection.dart';
import 'package:views/src/domain/entities/view_selection.dart';
import 'package:views/src/domain/entities/view_wallet.dart';
import 'package:views/src/domain/views_failure.dart';
import 'package:views/src/domain/views_port.dart';

final seedA = Fingerprint('a3f291c0');
final seedB = Fingerprint('7be044d1');

/// A port over fixed data that records every command, with the PINs it
/// received, so a test can check where they went and that nothing else kept
/// them.
final class FakeViewsPort implements ViewsPort {
  final _changes = StreamController<void>.broadcast();
  final calls = <String>[];

  /// Answers the next command with this failure, then forgets it.
  ViewsFailure? refuseNext;

  /// While set, [activate] waits for it before answering.
  Completer<void>? holdActivation;

  /// What [unbacked] answers, before it keeps only the asked seeds.
  List<Fingerprint> unbackedSeeds = const [];

  /// The seeds each opened view holds, when a test models memberships.
  Map<ViewId, Set<Fingerprint>> viewSeeds = const {};

  /// The seeds views this session did not open hold. By contract they never
  /// change a visible outcome, so this fake reads them nowhere.
  Set<Fingerprint> hiddenSeeds = const {};

  /// While set, [wallets] waits for it before answering.
  Completer<void>? holdWallets;

  /// While set, [delete] waits for it before answering.
  Completer<void>? holdDeletion;

  /// What [unbacked] answers when set, instead of [unbackedSeeds].
  ViewsFailure? unbackedFailure;

  /// What [wallets] answers when set, instead of [walletList].
  ViewsFailure? walletsFailure;

  @override
  List<ViewSummary> views;

  @override
  ViewId? active = const ViewId('all');

  List<ViewWallet> walletList = [
    ViewWallet(
      id: 'w1',
      label: 'Secure Bitcoin',
      network: BitcoinNetwork.mainnet,
      secret: seedA,
    ),
    ViewWallet(
      id: 'w2',
      label: 'Instant Payments',
      network: LiquidNetwork.mainnet,
      secret: seedA,
    ),
    ViewWallet(
      id: 'w3',
      label: 'Savings',
      network: BitcoinNetwork.mainnet,
      secret: seedB,
    ),
    const ViewWallet(
      id: 'w4',
      label: 'Coldcard Q',
      network: BitcoinNetwork.mainnet,
      secret: null,
    ),
  ];

  FakeViewsPort({bool protected = false})
    : views = [
        ViewSummary(
          id: const ViewId('all'),
          name: 'All wallets',
          isProtected: protected,
          backgroundEnabled: true,
        ),
      ];

  void emitChange() => _changes.add(null);

  @override
  Stream<void> get changes => _changes.stream;

  Result<T, ViewsFailure> _answer<T>(String call, T value) {
    calls.add(call);
    final failure = refuseNext;
    refuseNext = null;
    return failure == null ? Ok(value) : Err(failure);
  }

  @override
  Future<Result<List<ViewWallet>, ViewsFailure>> wallets() async {
    // Answers what the view held when the read started.
    final failure = walletsFailure;
    final listed = walletList;
    await holdWallets?.future;
    return failure == null ? Ok(listed) : Err(failure);
  }

  @override
  Future<Result<List<Fingerprint>, ViewsFailure>> unbacked({
    required Set<Fingerprint> secrets,
    required bool everyView,
  }) async {
    final asked = secrets.map((seed) => seed.hex).toList()..sort();
    calls.add('unbacked:${asked.join(',')}:$everyView');
    if (unbackedFailure case final failure?) return Err(failure);
    return Ok([
      for (final seed in unbackedSeeds)
        if (everyView || secrets.contains(seed)) seed,
    ]);
  }

  @override
  Future<Result<void, ViewsFailure>> activate(ViewId id) async {
    final result = _answer('activate:${id.value}', null);
    await holdActivation?.future;
    if (result is Ok) active = id;
    return result;
  }

  @override
  Future<Result<ViewSummary, ViewsFailure>> create({
    required String name,
    required ViewSelection selection,
    required NewViewProtection protection,
  }) async {
    final secrets = selection.secrets.map((s) => s.hex).toList()..sort();
    final wallets = selection.publicWallets.toList()..sort();
    final pins = switch (protection) {
      InheritedPin() => 'inherit()',
      EveryViewPin(:final pin) => 'everyView($pin)',
      SplitPins(:final everyView, :final own) => 'split($everyView,$own)',
      OwnPin(:final pin) => 'own($pin)',
    };
    final result = _answer(
      'create:$name:${secrets.join(',')}:${wallets.join(',')}:$pins',
      ViewSummary(
        id: const ViewId('new'),
        name: name,
        isProtected: protection is! InheritedPin || views.first.isProtected,
        backgroundEnabled: true,
      ),
    );
    if (result case Ok(:final value)) views = [...views, value];
    return result;
  }

  @override
  Future<Result<void, ViewsFailure>> setPin(ViewId id, String pin) async =>
      _answer('setPin:${id.value}:$pin', null);

  @override
  Future<Result<void, ViewsFailure>> rename(ViewId id, String name) async =>
      _answer('rename:${id.value}:$name', null);

  @override
  Future<Result<void, ViewsFailure>> delete(ViewId id) async {
    final result = _answer('delete:${id.value}', null);
    await holdDeletion?.future;
    if (result is Ok) {
      views = [
        for (final view in views)
          if (view.id != id) view,
      ];
      viewSeeds = {
        for (final MapEntry(:key, :value) in viewSeeds.entries)
          if (key != id) key: value,
      };
    }
    return result;
  }

  @override
  Future<Result<void, ViewsFailure>> setBackground(bool enabled) async {
    final result = _answer('background:$enabled', null);
    if (result is Ok) {
      views = [
        for (final view in views)
          view.id == active
              ? ViewSummary(
                  id: view.id,
                  name: view.name,
                  isProtected: view.isProtected,
                  backgroundEnabled: enabled,
                )
              : view,
      ];
    }
    return result;
  }
}
