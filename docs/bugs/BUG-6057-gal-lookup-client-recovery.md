## BUG-6057 · 初次绑定时游戏客户区不可用，恢复窗口后内嵌查词仍挂起
- **报告**：2026-12-14。首次检查目标窗口时客户区为空（最小化或切显示模式），窗口恢复后可以取词，但游戏内点击仍推进剧情。
- **真实性**：✅ 真 bug。根因在 `fushi/windows/runner/attached_text_surface_window.cpp` 的 `ResolveTarget` / `InspectTarget`：客户区为空时整个 inspect 硬失败，表面窗口没有创建，Dart 侧 `_attachTarget` 进 `_activationFailure`。表面窗口自带的最小化 / 位置 WinEvent 钩子（`InstallWinEventHooks`）因此没有地方观察窗口恢复。
- **[x] ① 修复（根因）** — 「客户区暂时为空」从身份失败改成几何状态：`ResolveTarget` 只确认身份，`InspectTarget` 在 `target_client_unavailable` 时照常建表面，返回 `targetMappingUnavailable`（`referenceClient` 为空）；`SyncToTarget` 把同一类错误也归为 `targetMappingUnavailable`（原先报 `targetUnavailable`，宿主当作硬失败）。三处共用 `IsClientGeometryUnavailable`。Dart 侧 `_attachTarget` 见到「身份有效 + `targetMappingUnavailable` + 无客户区」就进入等待，窗口恢复后由 runner 状态事件带来 `referenceClient` 再激活，同一句台词也能恢复。删掉了原作者按 `target_client_unavailable` 字符串在新台词到来时重试 inspect 的分支。
- **[x] ② 自动化测试** — `fushi/test/lookup/gal_attached_text_controller_test.dart`（等待与事件驱动恢复、两阶段握手下的延后激活、遵守已存的关闭配置、无 pending 状态的空客户区仍按失败处理）；`fushi/windows/runner/tests/attached_client_geometry_source_test.cpp` 钉住三处共用同一判据且 `ResolveTarget` 不再因空客户区失败。
- **备注**：窗口最小化 / 切显示模式的实机复测未做。
