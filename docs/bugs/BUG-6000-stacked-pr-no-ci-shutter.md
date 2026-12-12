## BUG-6000 · 叠在别的 PR 分支上的 PR 不跑 CI 快门，schema 快照这类守卫漏到合并时才红
- **报告**：2026-12-09（审查 PR #5060 时发现）
- **真实性**：✅ 真缺口。`.github/workflows/main.yml:11-12` 的 `pull_request.branches` 只有 `main` / `develop`，base 是上一层 PR 分支的叠层 PR（如 #5060 → `claude/audiobook-file-order-slots`）只跑 SonarCloud，analyze / 守卫 / 定向测试一个都不跑。#5060 的 pr4882b 在 `tables.dart` 加了 `srt_books.cues_not_split_files_json`，没重新 dump `packages/fushi_core/drift_schemas/drift_schema_v187.json`，`schema_upgrade_equivalence_test.dart`「快照与生成的 schema 同形」会红，PR 上却显示全绿（审查时补 dump，0936ed8ae4）。
- **[x] ① 已修复** — 拍板台 6r8wy7rCb5 委托，按仓库的叠层合并规则，只将最上层 PR 改投 develop。原 main.yml:11-12 只监听默认活动，改目标分支未推送新提交时漏检。现在额外监听 edited，对改目标分支的事件沿用普通 PR 的整套检查。纯标题或正文编辑隔离并发组、跳过入口与汇总，不能取消原运行或写 gate。
- **[x] ② 已加自动化测试** — fushi/test/build/pr_tiered_gate_guard_test.dart 检查普通 PR 的三种事件、改目标分支、手动触发、纯编辑的并发隔离及 gate 签发条件。
- **备注**：仍挂在上一层分支的 PR 不逐层触发。最上层改投 develop 后，按整串改动范围选择快门或全量。
