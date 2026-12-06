## BUG-5847 · stored-path-join-mixed-separators-windows-forward-slash-root
- **报告**：2026-12-05（第 3 批收口全量测试中发现，非用户报告；第 3 批引入）
- **真实性**：✅ 真。`packages/fushi_core/lib/src/storage/stored_path_mapper.dart` 的 `_join`（约 :244）对 Windows 形根一律用 `p.windows.joinAll`，根写成正斜杠 `D:/x` 时拼出 `D:/x\rel` 分隔符混写，`resolve(classify(x)) != x`；POSIX 宿主（dist 的 linux / mac worker）下游再用宿主 `p.dirname` 切这种路径就切错，表现为 `video_source_work_planner_test` 分组用例、`video_folder_group_coordinator_test` 只在 posix worker 红，Windows 上则显示混写路径。
- **[x] ① 已修复** — `_join` 沿用根自己的分隔符：根含反斜杠才按 `p.windows` 拼，其余（正斜杠 Windows 根、POSIX 根）一律 `/` 拼。
- **[x] ② 已加自动化测试** — `packages/fushi_core/test/stored_path_mapper_test.dart`「classify ∘ resolve 往返：正斜杠 / 反斜杠写的 Windows 根各按自己的分隔符拼回」（self-linux / wight-mac 跑绿）。
- **备注**：第 3 批收口分支 `b3-close`。
