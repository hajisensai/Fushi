// 测量条件固定：把被测 app 钉在固定的几个物理核上、限定内存额度，让结果不随本机当时
// 有多少空闲核 / 内存而变。内存额度由 StepProcesses(capMb) 的 Job Object 执行；这里管 CPU。
//
// 掩码设在本工具进程上，之后启动的子进程（app 与它的 WebView2）从第一条指令起就继承它。
// 别的程序仍可能被系统排到同几个核上，所以 app 另设为高于正常优先级，在这些核上优先跑。
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

const int _kProcessSetInformation = 0x0200;
const int _kAboveNormalPriorityClass = 0x8000;

final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');

/// 选最靠后的 [cores] 个物理核（系统杂活习惯落在 0 号核），含它们的全部超线程。
int uiPerfAffinityMask({
  required int cores,
  required int physicalCores,
  required int logicalProcessors,
}) {
  if (cores < 1 || cores > physicalCores) {
    throw ArgumentError.value(cores, 'cores', '本机有 $physicalCores 个物理核');
  }
  // 超过 64 个逻辑处理器时一个掩码盖不全；大小核混合时每核线程数不一致。
  if (logicalProcessors > 64 || logicalProcessors % physicalCores != 0) {
    throw UnsupportedError(
      '不支持的 CPU 结构：$physicalCores 核 $logicalProcessors 线程',
    );
  }
  final int threads = cores * (logicalProcessors ~/ physicalCores);
  int mask = 0;
  for (int i = logicalProcessors - threads; i < logicalProcessors; i++) {
    mask |= 1 << i;
  }
  return mask;
}

int uiPerfPhysicalCores() {
  final ProcessResult r = Process.runSync('powershell', <String>[
    '-NoProfile',
    '-Command',
    '(Get-CimInstance Win32_Processor | Measure-Object NumberOfCores -Sum).Sum',
  ]);
  return int.parse((r.stdout as String).trim());
}

/// 把本进程（以及之后启动的子进程）钉到 [mask]。
void pinThisProcess(int mask) {
  final int Function() current = _kernel32
      .lookupFunction<IntPtr Function(), int Function()>('GetCurrentProcess');
  final int Function(int, int) setMask = _kernel32
      .lookupFunction<Int32 Function(IntPtr, UintPtr), int Function(int, int)>(
        'SetProcessAffinityMask',
      );
  if (setMask(current(), mask) == 0) {
    throw StateError('SetProcessAffinityMask 失败');
  }
}

/// 子进程真正生效的掩码：结果里记它，而不是「我们打算设的」。
int affinityOf(int pid) => _withProcess(pid, 0x1000, (int handle) {
  final int Function(int, Pointer<UintPtr>, Pointer<UintPtr>) getMask =
      _kernel32.lookupFunction<
        Int32 Function(IntPtr, Pointer<UintPtr>, Pointer<UintPtr>),
        int Function(int, Pointer<UintPtr>, Pointer<UintPtr>)
      >('GetProcessAffinityMask');
  final Pointer<UintPtr> masks = calloc<UintPtr>(2);
  try {
    if (getMask(handle, masks, masks + 1) == 0) {
      throw StateError('GetProcessAffinityMask 失败');
    }
    return masks.value;
  } finally {
    calloc.free(masks);
  }
});

void raisePriority(int pid) => _withProcess(pid, _kProcessSetInformation, (
  int handle,
) {
  final int Function(int, int) setPriority = _kernel32
      .lookupFunction<Int32 Function(IntPtr, Uint32), int Function(int, int)>(
        'SetPriorityClass',
      );
  if (setPriority(handle, _kAboveNormalPriorityClass) == 0) {
    throw StateError('SetPriorityClass 失败');
  }
});

T _withProcess<T>(int pid, int access, T Function(int handle) body) {
  final int Function(int, int, int) open = _kernel32
      .lookupFunction<
        IntPtr Function(Uint32, Int32, Uint32),
        int Function(int, int, int)
      >('OpenProcess');
  final int Function(int) close = _kernel32
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
  final int handle = open(access, 0, pid);
  if (handle == 0) throw StateError('OpenProcess($pid) 失败');
  try {
    return body(handle);
  } finally {
    close(handle);
  }
}
