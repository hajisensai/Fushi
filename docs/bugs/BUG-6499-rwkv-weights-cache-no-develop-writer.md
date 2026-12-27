## BUG-6499 · RWKV 权重的 CI 缓存在 develop 上没有写入者，每次都去第三方现下载
- **报告**：2026-12-25（CI：PR #5812 的 `package-tests (rest)` 红在「Fetch RWKV weights」，raw.githubusercontent.com 返回 503，重试 3 次后失败；run 51692655731）
- **真实性**：✅ 真 bug。`main.yml` 与 `release.yml` 用 `actions/cache/restore` 读 `fushi-rwkv-model-*`，注释说由 `native-rwkv-gate.yml` 写；而 `native-rwkv-gate.yml` 只有 `pull_request` / `workflow_dispatch` 触发，写进去的条目在那条 PR 自己的桶里，别的 PR 与 develop 都读不到。失败日志里就是 `Cache not found for input keys`，`gh cache list --key fushi-rwkv` 为空。key 另外抄了三份，只含五个哈希，漏了 f32 权重与 architecture.json。
- **[x] ① 已修复** — 缓存步骤收进 `.github/actions/rwkv-weights-cache`（key 由 `fetch_model.sh` 的内容哈希得出，三处消费方共用、只读），`.github/workflows/actions-cache-warm.yml` 在每次 develop push 与每小时把缓存补齐。同类：iOS 的翻译生成缓存（`gen-i18n` 带 `entry: lib/main_ios.dart`，key 与其他平台不同）也只有人读，`_build-ios.yml` 补上与 macOS / Windows 一样的 `seed`。
- **[x] ② 已加自动化测试** — `fushi/test/build/workflow_cache_develop_writer_guard_test.dart`：每个只读缓存（`actions/cache/restore`、带 `save-if` 的 rust-cache）按「平台 + path + key」都要有一个 develop push / schedule 会跑的写入者。修之前红两条：RWKV 权重、iOS 翻译。
- **备注**：
  - 只有 develop 上写过一次之后 PR 才会命中；合入时的 push 就会触发第一次写。
  - 权重没有再分发许可，只放 Actions 缓存，不进 artifact / release / 仓库。
