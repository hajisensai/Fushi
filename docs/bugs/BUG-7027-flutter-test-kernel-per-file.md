## BUG-7027 · flutter-test-kernel-per-file
- **报告**：2026-12-31（用户转来朋友 Mac 机主的话：「我关掉了测试」「我发现写入和读取量太大了」）
- **真实性**：✅ 真 bug。Flutter 3.50.3 `packages/flutter_tools/lib/src/test/flutter_platform.dart` `_startTest` 给每个测试文件各编一份 kernel，`test_compiler.dart` 每次都 `reset()` 后整份写出。而 app 的 `fushi/test/flutter_test_config.dart` 引用 `app_model.dart` / `install_restricted_features.dart`，任何一个测试都连着整个 app：2026-12-31 用 frontend_server 按 flutter_tools 的参数编随机 36 个测试，每份 426～448 MB，中位 426 MB。一批 N 个文件就写 N × 430 MB。BUG-6915 只去掉了同一份内容的第二次写入。
- **[x] ① 已修复** — SDK 补丁 `ci/patches/flutter-sdk/3.50.3/0006-test-one-kernel-for-all-files.patch`：一次 `flutter test` 的全部文件编进一份 kernel，每个文件仍是自己的 flutter_tester 进程、自己的 listener 库，按环境变量选入口。编不过时退回逐个编。`fushi/tool/test_flow/suite_reads.c` 跟着按编号认测试。
- **[x] ② 已加自动化测试** — `fushi/test/tools/flutter_test_shared_kernel_test.dart`（真跑嵌套的 `flutter test`：整轮只有一份 kernel、三个文件三个进程、跑完删掉；一个文件编不过时只有它红）
- **备注**：试过并放弃：`--no-embed-source-text`（每份降到 226 MB，但 frontend_server 靠产物里的源码判断编译缓存过没过期，没有源码就每批都冷编译）。
