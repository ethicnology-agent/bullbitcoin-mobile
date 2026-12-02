import 'dart:ffi';
import 'dart:io' show Platform;

import '../domain/boot_clock.dart';

/// The platform's boot clock, read with `clock_gettime` through `dart:ffi`.
///
/// - Android and Linux: `CLOCK_BOOTTIME` (7), the clock behind
///   `SystemClock.elapsedRealtime`. clock_gettime(2) describes it as a
///   nonsettable clock identical to `CLOCK_MONOTONIC` "except that it also
///   includes any time that the system is suspended".
/// - iOS and macOS: `CLOCK_MONOTONIC` (6). Darwin's clock_gettime(3) says it
///   "will continue to increment while the system is asleep", unlike
///   `CLOCK_UPTIME_RAW` (8), which "does not increment while the system is
///   asleep" and is therefore not used.
///
/// Sources read on 2026-12-02: man7.org clock_gettime(2), and Darwin's
/// `Libc/gen/clock_gettime.3` and `Libc/include/_time.h` in
/// apple-oss-distributions/Libc.
final class SystemBootClock implements BootClock {
  const SystemBootClock();

  static const _linuxBoottime = 7;
  static const _darwinMonotonic = 6;

  @override
  Duration? now() {
    final int clock;
    if (Platform.isAndroid || Platform.isLinux) {
      clock = _linuxBoottime;
    } else if (Platform.isIOS || Platform.isMacOS) {
      clock = _darwinMonotonic;
    } else {
      return null;
    }
    final functions = _functions;
    if (functions == null) return null;
    final buffer = functions.malloc(sizeOf<_Timespec>()).cast<_Timespec>();
    if (buffer.address == 0) return null;
    try {
      if (functions.clockGettime(clock, buffer) != 0) return null;
      final seconds = buffer.ref.seconds;
      final nanoseconds = buffer.ref.nanoseconds;
      if (seconds < 0 || nanoseconds < 0) return null;
      return Duration(microseconds: seconds * 1000000 + nanoseconds ~/ 1000);
    } finally {
      functions.free(buffer.cast());
    }
  }

  static final _Functions? _functions = _Functions.load();
}

final class _Timespec extends Struct {
  @Long()
  external int seconds;

  @Long()
  external int nanoseconds;
}

typedef _ClockGettimeNative = Int32 Function(Int32, Pointer<_Timespec>);
typedef _ClockGettime = int Function(int, Pointer<_Timespec>);
typedef _MallocNative = Pointer<Void> Function(Size);
typedef _Malloc = Pointer<Void> Function(int);
typedef _FreeNative = Void Function(Pointer<Void>);
typedef _Free = void Function(Pointer<Void>);

final class _Functions {
  final _ClockGettime clockGettime;
  final _Malloc malloc;
  final _Free free;

  const _Functions(this.clockGettime, this.malloc, this.free);

  static _Functions? load() {
    try {
      final libc = DynamicLibrary.process();
      return _Functions(
        libc.lookupFunction<_ClockGettimeNative, _ClockGettime>(
          'clock_gettime',
        ),
        libc.lookupFunction<_MallocNative, _Malloc>('malloc'),
        libc.lookupFunction<_FreeNative, _Free>('free'),
      );
    } on ArgumentError {
      return null;
    }
  }
}
