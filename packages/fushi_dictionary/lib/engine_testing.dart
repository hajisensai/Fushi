/// 词典引擎的**同步句柄封装**，只给测试用。
///
/// 生产代码里原生句柄由引擎 isolate 独占（`FushiDicts` 的命令），宿主 isolate 上
/// 不许出现同步的词典 FFI；`fushi/test/lookup/local_lookup_single_entry_guard_test.dart`
/// 守着：任何包的 `lib/` 都不得 import 本文件。
library;

export 'src/engine/fushidicts.dart' show FushiDictsEngine;
