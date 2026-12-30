## BUG-6903 · develop 的 analyze 因守卫登记表双引号报 2 条 info，所有 PR 的 build 必红
- **报告**：2026-12-30（PR #6009 的 CI）
- **真实性**：✅ 真 bug。根因 `fushi/test/tools/git_entry_env_test.dart:7073` 与 `:7078`：`1d363553b56`（随 PR #6010 合入）给 Claude Code 钩子目录加的两条登记，键的前半截（`"const installedIn = (claudeDir) => …"`、`r"$script = Join-Path $env:USERPROFILE "`）里没有单引号却用了双引号，触发 `prefer_single_quotes`。`Run dart analyze` 有 info 就退出 1，之后每个 PR 的 `build (combined) / build` 都红，与 PR 自己的改动无关（run 52748479938）。
- **[x] ① 已修复** — 两截改成单引号字面量，键的内容不变（`d2362c7171a`，随 PR #6016 合入）。
- **[ ] ② 未加自动化测试** — `dart analyze` 本身就是检查。
- **备注**：#6010 改的是测试文件，合入时的门没有跑出这两条；修的时候一并看一眼原因。
