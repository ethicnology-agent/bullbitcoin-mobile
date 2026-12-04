import 'package:swaps/swaps.dart' show AutoswapRun, AutoswapFailure;
import 'package:primitives/primitives.dart';
import 'package:meta/meta.dart';

abstract interface class AutoswapProviderPort {
  @useResult
  Future<Result<String, AutoswapFailure>> execute(
    AutoswapRun run, {
    required LiquidNetwork network,
  });
}
