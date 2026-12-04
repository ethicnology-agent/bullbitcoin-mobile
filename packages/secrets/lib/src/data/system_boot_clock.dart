import 'dart:ffi';
import 'dart:io' show File, FileSystemException, Platform;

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
/// The boot is identified by:
/// - Android and Linux: `/proc/sys/kernel/random/boot_id`, a random UUID the
///   kernel draws at each boot. AOSP labels it `proc_random`
///   (`private/genfs_contexts`) and lets every domain, apps included, read it
///   (`allow domain proc_random:file r_file_perms;` in `private/domain.te`).
/// - iOS and macOS: the `kern.bootsessionuuid` sysctl, read with
///   `sysctlbyname`; xnu declares it `CTLFLAG_RD` in `bsd/kern/kern_sysctl.c`.
///
/// Sources read on 2026-12-02: man7.org clock_gettime(2); Darwin's
/// `Libc/gen/clock_gettime.3` and `Libc/include/_time.h` in
/// apple-oss-distributions/Libc; xnu `bsd/kern/kern_sysctl.c` in
/// apple-oss-distributions/xnu; AOSP system/sepolicy at main.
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

  @override
  String? bootId() => _bootId;

  @override
  Duration processElapsed() => _process.elapsed;

  static final Stopwatch _process = Stopwatch()..start();

  // A boot identifier does not change while the process runs.
  static final String? _bootId = _readBootId();

  static String? _readBootId() {
    try {
      if (Platform.isAndroid || Platform.isLinux) {
        final id = File('/proc/sys/kernel/random/boot_id')
            .readAsStringSync()
            .trim();
        return id.isEmpty ? null : id;
      }
      if (Platform.isIOS || Platform.isMacOS) return _functions?.bootSession();
    } on FileSystemException {
      return null;
    }
    return null;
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
typedef _SysctlByNameNative = Int32 Function(
  Pointer<Uint8>,
  Pointer<Void>,
  Pointer<Size>,
  Pointer<Void>,
  Size,
);
typedef _SysctlByName = int Function(
  Pointer<Uint8>,
  Pointer<Void>,
  Pointer<Size>,
  Pointer<Void>,
  int,
);

final class _Functions {
  final _ClockGettime clockGettime;
  final _Malloc malloc;
  final _Free free;
  final _SysctlByName? sysctlByName;

  const _Functions(
    this.clockGettime,
    this.malloc,
    this.free,
    this.sysctlByName,
  );

  /// `kern.bootsessionuuid`, or null when it cannot be read.
  String? bootSession() {
    final sysctl = sysctlByName;
    if (sysctl == null) return null;
    const name = 'kern.bootsessionuuid';
    const capacity = 64;
    final namePointer = malloc(name.length + 1).cast<Uint8>();
    final value = malloc(capacity).cast<Uint8>();
    final length = malloc(sizeOf<Size>()).cast<Size>();
    try {
      if (namePointer.address == 0 ||
          value.address == 0 ||
          length.address == 0) {
        return null;
      }
      for (var i = 0; i < name.length; i++) {
        namePointer[i] = name.codeUnitAt(i);
      }
      namePointer[name.length] = 0;
      length.value = capacity;
      if (sysctl(namePointer, value.cast(), length, nullptr, 0) != 0) {
        return null;
      }
      final bytes = <int>[
        for (var i = 0; i < length.value && i < capacity; i++)
          if (value[i] != 0) value[i],
      ];
      final id = String.fromCharCodes(bytes).trim();
      return id.isEmpty ? null : id;
    } finally {
      free(namePointer.cast());
      free(value.cast());
      free(length.cast());
    }
  }

  static _Functions? load() {
    try {
      final libc = DynamicLibrary.process();
      return _Functions(
        libc.lookupFunction<_ClockGettimeNative, _ClockGettime>(
          'clock_gettime',
        ),
        libc.lookupFunction<_MallocNative, _Malloc>('malloc'),
        libc.lookupFunction<_FreeNative, _Free>('free'),
        Platform.isIOS || Platform.isMacOS
            ? libc.lookupFunction<_SysctlByNameNative, _SysctlByName>(
                'sysctlbyname',
              )
            : null,
      );
    } on ArgumentError {
      return null;
    }
  }
}
