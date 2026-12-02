## BUG-5814 · 后台 isolate 里根注册表没登记：路径列换算在 `Isolate.run` / `compute` 闭包里抛 StateError
- **报告**：2026-12-03（第 3 批 D2-core 复审第 5 轮跑定向测试时发现，非用户报告）
- **真实性**：✅ 真 bug。`rootRegistry` 是每个 isolate 一份的静态单例，`Isolate.run` / `compute` 起的 isolate 里没登记根，闭包（含它调到的任何函数）一碰 `resolve` / `tryResolve` / `toStored` / `localPathOrEmpty` 就抛 `StateError`。实测：`fushi/lib/src/sync/book_content_recovery.dart` `_scanMissing` 在 `Isolate.run` 里解析 `extract_dir`，云书恢复整段失败（`sync_orchestrator_test` cloud book recovery）。D2-core 把读写路径列改成 `StoredPath` + 根注册表换算后，这一类调用点都会撞上。
- **[ ] ① 部分修复** — D2-core 已做：
  - fushi_core 新增 `runIsolateWithRoots`（`packages/fushi_core/lib/src/storage/root_registry.dart`），把本 isolate 的宿主受管根与库里定义的根原样带进子 isolate 再跑；
  - 引用 `rootRegistry.` 的库（文件 + 它的 part，共 32 个库约 70 处 `Isolate.run`、7 处 `compute`）一律改走它；
  - 守卫 `packages/fushi_core/test/isolate_root_registry_guard_test.dart`：引用 `rootRegistry.` 的库里不得出现裸 `Isolate.run` 与两参 `compute(fn, message)`。

  **未覆盖（根本解待拍板）**：守卫按「库里直接引用 `rootRegistry.`」判，**传递调用**漏网：一个不直接引用注册表的库在 `Isolate.run` 里调用别处会换算路径的函数（例如引擎 `pdfBookFilePath`、各仓库的读出换算）照样会抛；`Isolate.spawn` 起的 worker 也不在守卫内。根本解：仓库内一律禁止裸 `Isolate.run` / `compute`（全仓约 188 个文件），统一经 `runIsolateWithRoots`，用 custom lint（`fushi_lints`）或守卫按全仓判；`Isolate.spawn` 的入口函数自己按消息里带的根表登记。归 D2-app。
- **[x] ② 已加自动化测试** — 守卫 `isolate_root_registry_guard_test.dart`；回归用例 `fushi/test/sync/sync_orchestrator_test.dart`「cloud book recovery restores only a missing, unambiguous local book」（两个变体）。
- **备注**：子 isolate 里登记的是起跑那一刻的根表快照；后台计算期间宿主改根（数据根迁移、改下载根）不会同步进去，这与改根前要先停掉后台任务的现有约束一致。
