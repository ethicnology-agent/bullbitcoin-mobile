import 'package:bull_payjoin/bull_payjoin.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/storage.dart';

final class SecretsPayjoinView implements PayjoinViewScope {
  final ActiveView? Function() _capture;

  const SecretsPayjoinView(this._capture);

  @override
  bool get isCurrent => _capture() != null;

  @override
  PayjoinViewScope capture() => _CapturedPayjoinView(_capture());

  @override
  Future<Result<bool, PayjoinFailure>> holdsWallet(String walletId) =>
      capture().holdsWallet(walletId);
}

final class _CapturedPayjoinView implements PayjoinViewScope {
  final ActiveView? _view;
  const _CapturedPayjoinView(this._view);

  @override
  PayjoinViewScope capture() => this;

  @override
  bool get isCurrent => _view?.isCurrent ?? false;

  @override
  Future<Result<bool, PayjoinFailure>> holdsWallet(String walletId) async {
    final view = _view;
    if (view == null) return const Err(PayjoinStorageFailure());
    return (await view.holdsWallet(walletId))
        .mapErr((_) => const PayjoinStorageFailure());
  }
}
