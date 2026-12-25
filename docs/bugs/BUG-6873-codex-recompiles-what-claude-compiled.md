## BUG-6873 · codex-recompiles-what-claude-compiled
- **报告**：2026-12-25（用户：codex 机器首次准备 12～18 分钟，Claude 的冷机器只要 2 分钟）
- **真实性**：✅ 真 bug。日志分段：codex 那轮的准备几乎全在编 Rust，`fushi_fsrs` 5～7 分钟、`fushi_compute` 3～4 分钟，8 台各编一遍；同一源码键的库 Claude 的信箱里早就有。根因有两处：`fushi/tool/cloud_worker.dart` 取库只看自己工具链（系统 + 编译器版本的哈希）的分支，Ubuntu 24.04 和 Debian 13 互相看不见；两家的信箱是两个仓库，机器只够得着自己那家的
- **[x] ① 已修复** — 机器读信箱里所有工具链的原生库分支，不是自己那种的先当场加载一次（符号全部绑定），加载得了才用，自己的分支仍只写自己编的；本机调度器两家信箱都够得着，把每家的分支原样抄到另一家（`sched_remote_cloud.dart` `SchedCloudNativeMirror`，`claude/cloud-native-from-<哪家>-<工具链>`）
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_cloud_worker_test.dart`「别种机器编的库」（真加载，只在 Linux 跑）、`sched_cloud_test.dart`「两家的原生库互相抄」
- **备注**：先做过实验：Claude 编的 8 个库各取一份，在 Debian 13 的 glibc 2.41 下全部加载成功；它们只依赖 glibc ≤ 2.38，libstdc++ 是静态的。两家都没编过的新源码，同时在场的机器仍会各编一遍
