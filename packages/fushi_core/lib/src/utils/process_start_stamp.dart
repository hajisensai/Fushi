/// 本进程的启动时刻（操作系统记的那个），给「这个进程这一生」起一个跨 isolate、跨
/// engine 都一致、别的进程（包括日后复用同一个 pid 的进程）拿不到的名字。
///
/// 专属临时根的进程会话按它命名（`scratch_root.dart`）：只用 pid 的话，进程死后同一个
/// pid 被新进程复用，新进程会把上一个进程留下的会话当成自己的。同一个进程里的每个
/// isolate（后台 isolate、Android 主进程里的副 engine）读到的是同一个值，所以它们
/// 不用互相传话就知道自己属于哪个会话。
///
/// 来源（都是原生计时的原值，不换算成墙钟——只用来比相等）：
///
/// - Windows：`GetProcessTimes` 的创建时刻（FILETIME，100 ns）；
/// - Linux / Android：`/proc/self/stat` 第 22 列 starttime（开机后的时钟滴答）；
/// - macOS / iOS：`sysctl(KERN_PROC_PID)` 的 `p_starttime`（微秒）。
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:fushi_failures/fushi_failures.dart';

int? _cached;

/// 本进程的启动时刻（平台原值，见库注释）。同步；每个 isolate 第一次调用时读一次。
int processStartStamp() => _cached ??= _read();

int _read() {
  if (Platform.isWindows) return _windows();
  if (Platform.isLinux || Platform.isAndroid) return _procSelfStat();
  if (Platform.isMacOS || Platform.isIOS) return _darwin();
  // 五个目标平台之外没有宿主：走到这里是构建 / 平台门控写错了。
  throw InvariantError(
    'process start time is not available on ${Platform.operatingSystem}',
  );
}

/// `/proc/self/stat` 的第 22 列。第 2 列（进程名）带括号且可能含空格，从最后一个
/// `)` 之后数：那里的第一列是第 3 列。
int parseProcStatStartTime(String stat) {
  final int close = stat.lastIndexOf(')');
  if (close < 0) {
    throw FormatException('malformed /proc/self/stat', stat);
  }
  final List<String> fields = stat
      .substring(close + 1)
      .trim()
      .split(RegExp(r'\s+'));
  // fields[0] 是第 3 列，第 22 列在 fields[19]。
  if (fields.length < 20) {
    throw FormatException('malformed /proc/self/stat', stat);
  }
  return int.parse(fields[19]);
}

int _procSelfStat() =>
    parseProcStatStartTime(File('/proc/self/stat').readAsStringSync());

typedef _GetCurrentProcessNative = IntPtr Function();
typedef _GetCurrentProcess = int Function();
typedef _GetProcessTimesNative =
    Int32 Function(
      IntPtr process,
      Pointer<Uint64> creation,
      Pointer<Uint64> exit,
      Pointer<Uint64> kernel,
      Pointer<Uint64> user,
    );
typedef _GetProcessTimes =
    int Function(
      int process,
      Pointer<Uint64> creation,
      Pointer<Uint64> exit,
      Pointer<Uint64> kernel,
      Pointer<Uint64> user,
    );

int _windows() {
  final DynamicLibrary kernel32 = DynamicLibrary.open('kernel32.dll');
  final _GetCurrentProcess current = kernel32
      .lookupFunction<_GetCurrentProcessNative, _GetCurrentProcess>(
        'GetCurrentProcess',
      );
  final _GetProcessTimes times = kernel32
      .lookupFunction<_GetProcessTimesNative, _GetProcessTimes>(
        'GetProcessTimes',
      );
  // FILETIME 是两个 DWORD（低位在前），小端机上按 Uint64 读就是它的值。
  final Pointer<Uint64> buffer = calloc<Uint64>(4);
  try {
    if (times(current(), buffer, buffer + 1, buffer + 2, buffer + 3) == 0) {
      throw const OSError('GetProcessTimes failed');
    }
    return buffer.value;
  } finally {
    calloc.free(buffer);
  }
}

typedef _SysctlNative =
    Int32 Function(
      Pointer<Int32> name,
      Uint32 nameLength,
      Pointer<Uint8> oldValue,
      Pointer<Size> oldLength,
      Pointer<Void> newValue,
      Size newLength,
    );
typedef _Sysctl =
    int Function(
      Pointer<Int32> name,
      int nameLength,
      Pointer<Uint8> oldValue,
      Pointer<Size> oldLength,
      Pointer<Void> newValue,
      int newLength,
    );

int _darwin() {
  final _Sysctl sysctl = DynamicLibrary.process()
      .lookupFunction<_SysctlNative, _Sysctl>('sysctl');
  // CTL_KERN = 1, KERN_PROC = 14, KERN_PROC_PID = 1。
  const int kinfoProcCapacity = 1024; // sizeof(struct kinfo_proc) = 648（LP64）
  final Pointer<Int32> mib = calloc<Int32>(4);
  final Pointer<Uint8> info = calloc<Uint8>(kinfoProcCapacity);
  final Pointer<Size> length = calloc<Size>();
  try {
    mib[0] = 1;
    mib[1] = 14;
    mib[2] = 1;
    mib[3] = pid;
    length.value = kinfoProcCapacity;
    if (sysctl(mib, 4, info, length, nullptr, 0) != 0 || length.value < 16) {
      throw const OSError('sysctl(KERN_PROC_PID) failed');
    }
    // kinfo_proc 的第一个成员 kp_proc（extern_proc）以 p_un 联合开头，其中
    // __p_starttime 是 struct timeval：tv_sec（long）+ tv_usec（int32）。
    final int seconds = info.cast<Int64>().value;
    final int micros = (info + 8).cast<Int32>().value;
    return seconds * 1000000 + micros;
  } finally {
    calloc.free(mib);
    calloc.free(info);
    calloc.free(length);
  }
}
