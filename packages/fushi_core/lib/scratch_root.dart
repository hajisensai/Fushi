/// 专属临时根的窄入口：只有 `dart:io`、`package:path` 与读本进程启动时刻、持进程级
/// 文件锁的系统调用（`dart:ffi`），不带数据库、不带任何网络通道。依赖面要逐项审的调用方（离线安装器）import 这个库，而不是整个
/// `fushi_core.dart` 桶文件。
library;

export 'src/utils/scratch_root.dart';
