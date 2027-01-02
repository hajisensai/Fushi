## BUG-7078 · fushi_server gate：三处多余 import 让 server 检查一直红
- **报告**：2027-01-01（PR #6209 的 CI 转回）
- **真实性**：✅ 真红，develop 既有。`dart analyze` 报 3 条 warning 退出 2：`packages/fushi_server/lib/src/word_audio_host.dart:23`、`packages/fushi_server/test/word_audio_host_test.dart:8`（`word_audio_request.dart` 已由 `fushi_remote_lookup_service.dart` 再导出）、`packages/fushi_server/test/external_anki_test.dart:9`（`pending_mine_store.dart` 未使用）。develop 的 940ee8eec、1d19646c3 上同一检查也失败，12ae1f8e8 上这三行仍在。
- **[x] ① 已修复** — `f4bca8b92d7` 删除了上列三处导入。两个词音文件通过 `fushi_remote_lookup_service.dart` 取得请求类型，外部 Anki 测试不再导入未使用的存储实现。
- **[x] ② 已有自动化检查** — [develop 的 CI 运行 53229350504](https://github.com/hajisensai/Fushi/actions/runs/53229350504)（`33c23fa9f61`）的静态分析和全部测试分片通过。
- **备注**：与 PR #6209 无关（没有改动这三个文件），只登记。
