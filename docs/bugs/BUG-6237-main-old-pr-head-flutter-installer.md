## BUG-6237 · main.yml 给早于 setup-fushi-flutter 的 PR head 补装安装动作（过渡期兼容层，待清理）
- **报告**：2026-12-14（用户：PR #5160 审查，临时兼容层登记）
- **真实性**：✅ 过渡期兼容层，不是缺陷。`main.yml` 的 `unit-tests` 全量时检出**同仓 PR 的头提交**（`.github/workflows/main.yml` 的 checkout `ref: …head.sha`），而 Flutter 版本统一改由 composite action `.github/actions/setup-fushi-flutter`（读 `fushi/.fvmrc`）安装（PR #5160）。在它合入前分叉、还没合 develop 的同仓 PR，头提交里没有这个 action，`uses: ./.github/actions/setup-fushi-flutter` 会找不到文件。
  - 兼容层：`.github/workflows/main.yml` 的「Check out the Flutter installer for older PR heads」（带 `path: .ci-toolchain` 的稀疏 checkout，只取运行这份 workflow 的确切提交 `github.workflow_sha` 里的 `action.yml`）+「Provide Flutter installer for older PR heads」（复制进位、删副本）+「Restore the original PR head before testing」（测试前撤掉补入的文件）。不调用被测源码树里的任何脚本（旧 head 里未必有）。
  - 影响范围：仅同仓 PR、仅头提交缺 `setup-fushi-flutter/action.yml` 时触发；fork PR 测合并引用，不走这条。
  - 守卫：`fushi/test/build/toolchain_pins_guard_test.dart`「a same-repository PR can test a head older than the Flutter installer」。
- **[ ] ① 未修复** — 清理条件：所有开着的同仓 PR 的头提交都含 `.github/actions/setup-fushi-flutter/action.yml`（`gh pr list --state open --json headRefOid,isCrossRepository` 逐个 `git cat-file -e <sha>:.github/actions/setup-fushi-flutter/action.yml`）。满足后删掉上面三步与守卫里对应的用例，再勾 ①。
- **[ ] ② 未加自动化测试** — 清理时把守卫用例改为断言这三步不存在。
- **备注**：`release-server.yml` 的同类补装（旧源码 tag 缺 `rust-toolchain.toml` / 两个安装 action）是长期场景，不在本条：它的适用范围与清理条件（`SERVER_BUILD_FLOOR` 前移到含 `rust-toolchain.toml` 的提交后删）写在该 workflow 的注释里。
