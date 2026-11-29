/// 专属临时根的窄入口：只有 `dart:io` 与 `package:path`，不带数据库、不带任何网络
/// 通道。依赖面要逐项审的调用方（离线安装器）import 这个库，而不是整个
/// `fushi_core.dart` 桶文件。
library;

export 'src/utils/scratch_root.dart';
