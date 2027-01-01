## BUG-7075 · macOS / Linux 上 Fushi 退出后，漫画源的 Java 进程还留在后台占满 CPU
- **报告**：2027-01-01（应用内反馈 QzamZkfRUe）
- **真实性**：✅ 真 bug。`fushi/lib/src/utils/misc/child_process_containment.dart`：Windows 用 Job Object 保证子进程跟着退，macOS / Linux 是空实现。应用走快速退出、崩溃或被强制退出时，`DesktopMihonRuntime.dispose` 来不及跑，Java 进程就成了孤儿。
- **[x] ① 已修复** — sidecar 盯着自己的 stdin（`HostLifeline.kt`）：管道另一端在 Fushi 手里，Fushi 无论怎么没的，系统都会关掉它，sidecar 读到结尾立刻结束。宿主在 macOS / Linux 上用 `FUSHI_MIHON_STDIN_LIFELINE=1` 开启；Windows 仍由 Job Object 管，手动运行不受影响。
- **[x] ② 已加自动化测试** — `HostLifelineTest.kt`；`fushi/test/build/mihon_vendored_server_guard_test.dart` 守两边的约定。另在 Linux 上真构建 sidecar，杀掉宿主后旧约定仍在跑、新约定 3 秒内结束。
- **备注**：反馈里 CPU 占满的直接原因没有查到，只保证不再留孤儿进程。同一条反馈里「从下载目录运行时更新失败」不在这次修复里。
