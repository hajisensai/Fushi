## BUG-7125 · setup-silent-wait-on-sdk-launcher-lock
- **报告**：2027-01-02（应用内反馈 #PxENZr3e2o：初始化在 pub get 与 gen_i18n 之间停 80 分钟，日志看不出停在哪）
- **真实性**：✅ 真 bug（看不见，且有几处会不出声地无限等）。那一次的日志已经没有，具体停在哪一步无法证实。两步之间只有 `tool/pub_get_standalone.sh`，它用 SDK 的 `bin/dart` 启动器起三次 pub：Windows 上启动器转给 `dart.bat`，`bin/internal/shared.bat` `:acquire_lock` 抢不到 `flutter.bat.lock` 就 `GOTO` 空转，错误输出丢掉、没有上限；macOS 上 `shared.sh` 没有 flock 时用 `mkdir` 当锁，被强杀一次就再也抢不到。SDK 条目全机共用，任何检出占着它，这里就停住。同类不出声的等待还有 `gen_i18n.dart:101`、`patched_pub.dart:620,856`、`flutter_sdk_store.dart:1742,1763` 的 `FileLock.blocking*`（行号为修前）。门把初始化的输出只写进 `setup.log`，屏幕上什么都没有。
- **[x] ① 根因修复** — 初始化里的 Dart 与 flutter 工具一律直接起 SDK 自带的可执行文件，不经启动器，那把锁不再参与；五处文件锁改用 `said_lock.dart` `lockSaying`，等的时候说出在等什么、谁拿着；每一步记进 `.dart_tool/fushi_setup_steps.jsonl`，合并门边跑边打印当前步骤、结束列出每步用时，`heavy.dart --status` 列出正在跑的初始化和合并门。
- **[x] ② 自动化测试** — `fushi/test/tools/setup_steps_test.dart`（分步记录、状态、锁、不经启动器、不许直接 `FileLock.blocking`）；`local_gate_lock_test.dart`；`standalone_packages_guard_test.dart` 的 `--print-dart`。
- **备注**：顺带省时：一次启动器比直接起慢约 3 秒（实测 4.4 秒对 1.5 秒），初始化里有 8 次。
