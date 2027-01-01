## BUG-7078 · fushi_server gate：三处多余 import 让 server 检查一直红
- **报告**：2027-01-01（PR #6209 的 CI 转回）
- **真实性**：✅ 真红，develop 既有。`dart analyze` 报 3 条 warning 退出 2：`packages/fushi_server/lib/src/word_audio_host.dart:23`、`packages/fushi_server/test/word_audio_host_test.dart:8`（`word_audio_request.dart` 已由 `fushi_remote_lookup_service.dart` 再导出）、`packages/fushi_server/test/external_anki_test.dart:9`（`pending_mine_store.dart` 未使用）。develop 的 940ee8eec、1d19646c3 上同一检查也失败，12ae1f8e8 上这三行仍在。
- **[ ] ① 未修复** — 删掉这三行 import。
- **[ ] ② 未加自动化测试** — 检查本身就是守卫。
- **备注**：与 PR #6209 无关（没有改动这三个文件），只登记。
