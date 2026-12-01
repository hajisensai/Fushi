## BUG-5674 · sha256-hex-validators-scattered
- **报告**：2026-12-01（架构重构 Q1 / update-stack-fork 遗留，arch/update-stack）
- **真实性**：✅ 真遗留（同一判据多份实现，非用户可见故障）。自更新栈与推荐包 / TTS 包已收口到 `packages/fushi_engine/lib/utils/misc/sha256_digest.dart`（`isSha256Hex` / `normalizeSha256Digest`），但其它域仍各自写 64 位 hex 正则：`packages/fushi_engine/lib/sync/manga_ocr_content_cache.dart:29`、`packages/fushi_engine/lib/sync/tls/fushi_pinning_http.dart:22`。
- **[ ] ① 未修复** — 根本方案：两处改用 `isSha256Hex` / `normalizeSha256Digest`，并把 `update_stack_single_source_guard_test.dart` 的「不得自写 `[0-9a-f]{64}`」扩到 `packages/fushi_engine/lib/**` 与 `fushi/lib/**`（白名单只留 `sha256_digest.dart`）。未在本 PR 做：两处分属 sync / TLS 钉扎，不在 Q1 范围，且 sync 域有在途 PR（sync-kind-registry）。
- **[ ] ② 未加自动化测试** — 做时随守卫扩面一起补。
- **备注**：
