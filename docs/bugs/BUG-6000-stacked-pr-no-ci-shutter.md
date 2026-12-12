## BUG-6000 · 叠在别的 PR 分支上的 PR 不跑 CI 快门，schema 快照这类守卫漏到合并时才红
- **报告**：2026-12-09（审查 PR #5060 时发现）
- **真实性**：✅ 真缺口。`.github/workflows/main.yml:11-12` 的 `pull_request.branches` 只有 `main` / `develop`，base 是上一层 PR 分支的叠层 PR（如 #5060 → `claude/audiobook-file-order-slots`）只跑 SonarCloud，analyze / 守卫 / 定向测试一个都不跑。#5060 的 pr4882b 在 `tables.dart` 加了 `srt_books.cues_not_split_files_json`，没重新 dump `packages/fushi_core/drift_schemas/drift_schema_v187.json`，`schema_upgrade_equivalence_test.dart`「快照与生成的 schema 同形」会红，PR 上却显示全绿（审查时补 dump，0936ed8ae4）。
- **[ ] ① 未修复** — 方向待定：快门对叠层 PR 也跑（`branches` 放开或按 base 链判），或叠层 PR 在 PR 说明里强制贴本机快门结果。改 CI 触发面涉及 required checks（见 main.yml 注释 2026-12-07 拍板 infra-develop-required-checks），需上拍板台。
- **[ ] ② 未加自动化测试** —
- **备注**：合并任务在推 develop 前跑全量 analyze + 守卫，最终会拦下，但那时整串叠层 PR 已合到集成分支，返工成本高。
