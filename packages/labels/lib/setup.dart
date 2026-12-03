import 'package:bull_logger/bull_logger.dart';
import 'package:bull_payjoin/bull_payjoin.dart';
import 'package:get_it/get_it.dart';
import 'package:labels/labels.dart';
import 'package:labels/src/public/labels.dart' show LabelsSetup;
import 'package:labels/src/data/payjoin_labels_adapter.dart';
import 'package:primitives/primitives.dart';
import 'package:secrets/custody.dart' show CustodyLock;
import 'package:sync/sync.dart';

export 'src/data/session_label_views.dart' show SessionLabelViews;
export 'src/domain/label_view.dart' show LabelView, LabelViews;
export 'src/public/labels.dart' show LabelsSetup;

void setupLabels(
  GetIt services,
  Labels labels, {
  Future<Result<List<String>, Failure>> Function(String)?
  systemLabelDestinations,
}) {
  services.registerSingleton<Labels>(
    labels,
    dispose: (value) async {
      final closed = await value.close();
      if (closed case Err(:final failure)) {
        log.warning('Labels close unconfirmed', error: failure.runtimeType);
      }
    },
  );
  services.registerSingleton<FreezeStorePort>(labels.freezes);
  services.registerSingleton<ReservedAddressPort>(labels.reservedAddresses);
  services.registerLazySingleton<PayjoinLabelsPort>(
    () => AppPayjoinLabelsAdapter(
      (walletId, label) => CustodyLock.run(() async {
        final destinations = await systemLabelDestinations?.call(walletId);
        if (destinations case Ok(:final value)) {
          if (await labels.storeSystemLabel(label, value) case Ok()) return;
        }
        throw const FormatException('System label storage unavailable');
      }),
    ),
  );
}
