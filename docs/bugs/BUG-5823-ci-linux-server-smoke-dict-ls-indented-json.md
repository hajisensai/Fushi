## BUG-5823 · ci-linux-server-smoke-dict-ls-indented-json
- **报告**：2026-12-03（PR #4836 复审：PR CI `linux-server` 在 smoke 步骤红「dict add did not land the smoke dictionary」，与该 PR 改动无关，develop 尖端同样会红）
- **真实性**：✅ 真 bug（CI 脚本）。`dict ls --json` 走 CLI 唯一的 JSON 渲染 `formatJson`（`packages/fushi_cli/lib/src/cli_output.dart:118`，缩进两格：`"name": "ci-smoke"`），smoke 却按紧凑格式 grep：`.github/workflows/build-multiplatform.yml:983` 的 `grep -q '"name":"ci-smoke","type":"term"'`，冒号后的空格与换行都对不上，词典明明落库了也判失败。
- **根因**：smoke 断言按 JSON 的文本排版匹配，而不是按 JSON 值；`formatJson` 改成缩进输出后断言没跟上。
- **[x] ① 已修复**（已核实合入 `develop @ d0668e7b`：`.github/workflows/build-multiplatform.yml:1016` 已改为 `jq -e 'any(.[]; .name == "ci-smoke" and .type == "term")'` 按 JSON 结构判定） — 根本改法：smoke 用 `jq -e '.. | objects | select(.name == "ci-smoke" and .type == "term")'` 之类按值判定（同一步骤里其余对 `--json` 输出的 `grep '"key":'` 断言一并改成 `jq`），不回去改 `formatJson`（它是机器可读输出的唯一渲染，缩进是拍过的口径）。
- **[x] ② 已加自动化测试**（已核实：`.github/workflows/build-multiplatform.yml:1016` `linux-server` smoke 步骤即回归校验） — 修后 PR CI `linux-server` 的 smoke 步骤即回归测试。
- **备注**：不归 PR #4836（native_always 守卫）修；由合并任务 / 集成方按根因改。
