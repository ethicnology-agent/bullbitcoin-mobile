import 'dart:async';

import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart' show ViewId, ViewSummary;
import 'package:views/src/domain/entities/linked_account.dart';
import 'package:views/src/domain/entities/view_pin_plan.dart';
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

  /// What [unbackedFor] answers.
  List<Fingerprint> unbacked = const [];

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
  Future<Result<List<ViewWallet>, ViewsFailure>> wallets() async =>
      Ok(walletList);

  @override
  Future<Result<List<Fingerprint>, ViewsFailure>> unbackedFor(
    Set<Fingerprint> secrets, {
    required bool withPin,
  }) async {
    calls.add('unbacked:${secrets.map((s) => s.hex).join(',')}:$withPin');
    return Ok(unbacked);
  }

  @override
  Future<Result<void, ViewsFailure>> activate(ViewId id) async {
    final result = _answer('activate:${id.value}', null);
    if (result is Ok) active = id;
    return result;
  }

  @override
  Future<Result<ViewSummary, ViewsFailure>> create(
    String name, {
    required ViewSelection selection,
    required ViewPinPlan plan,
    List<String> pins = const [],
    String? currentPin,
  }) async {
    final secrets = selection.secrets.map((s) => s.hex).toList()..sort();
    final wallets = selection.publicWallets.toList()..sort();
    final result = _answer(
      'create:$name:${secrets.join(',')}:${wallets.join(',')}:'
      '${plan.name}(${pins.join(',')}):${currentPin ?? '-'}',
      ViewSummary(
        id: const ViewId('new'),
        name: name,
        isProtected: plan != ViewPinPlan.none,
        backgroundEnabled: true,
      ),
    );
    if (result case Ok(:final value)) views = [...views, value];
    return result;
  }

  @override
  Future<Result<void, ViewsFailure>> setPin(
    ViewId id, {
    required String pin,
    required String currentPin,
  }) async => _answer('setPin:${id.value}:$pin:$currentPin', null);

  @override
  Future<Result<void, ViewsFailure>> rename(ViewId id, String name) async =>
      _answer('rename:${id.value}:$name', null);

  @override
  Future<Result<void, ViewsFailure>> delete(ViewId id) async =>
      _answer('delete:${id.value}', null);

  @override
  Future<Result<void, ViewsFailure>> setBackground(bool enabled) async =>
      _answer('background:$enabled', null);
}

/// Each kind's published seed read, answering [linked].
Map<LinkedAccountKind, SeedsSource> seedSources(List<LinkedAccount> linked) => {
  for (final kind in LinkedAccountKind.values)
    kind: () =>
        () async => Ok([
          for (final account in linked)
            if (account.kind == kind) account.parent,
        ]),
};
