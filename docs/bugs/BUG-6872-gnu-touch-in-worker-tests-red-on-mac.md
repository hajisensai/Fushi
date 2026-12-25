## BUG-6872 · 调度脚本的测试用了 Mac 不认的 touch 写法，派到 Mac 上必红
- **报告**：2026-12-25（PR #5859 的相关测试，`dist_slot_test` 在 `self-mac` 上红 4 条：touch: out of range or illegal time specification）
- **真实性**：✅ 真 bug（测试）。`fushi/test/tools/dist_slot_test.dart`、`dist_shim_test.dart` 用 GNU 专有的 `touch -d "@秒数"` 把锁的心跳调旧，BSD `touch` 不认；其中一处不看退出码，心跳没变，后面的用例才等到超时。测试外移后它们会被派到 Mac。
- **[x] ① 已修复** — 新增 `fushi/test/helpers/touch_ago.dart`，GNU / BSD 都认，三处改用它，并检查退出码。
- **[x] ② 已加自动化测试** — 就是这两份测试本身；调心跳失败现在当场报错。这条命令在 Git Bash 与 macOS 上各实跑过一次，时间都调到 600 秒前。
- **备注**：`dist_cache_test.dart` 早有自己的 Mac 退路，没动。
