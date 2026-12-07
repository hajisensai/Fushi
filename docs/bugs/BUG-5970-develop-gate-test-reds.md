## BUG-5970 · develop 门既有红：首页海报路径断言、节流墙钟断言、library_map POSIX 路径
- **报告**：2026-12-08（PR #5008 / #5005 的本机门 `local_gate` 同样红出；合并任务登记）
- **真实性**：✅ 真红（测试层，产品行为正确）：① `fushi/test/pages/home_dashboard_page_test.dart` 三条海报用例拿临时目录拼的原样字符串比，v187 / BUG-5878 起根外路径存规范形（`canonicalExternalPath`，Windows 盘符路径收成反斜杠，`packages/fushi_core/lib/src/storage/stored_path.dart`），解出来的路径分隔符不同；② `dlsite_client_test`「限速跨实例生效」/ `book_catalog_parsers_test`「节流」按墙钟量请求间隔，负载下前一个定时器晚醒、后一个准点，真实时间差低于间隔（gate 实测 93ms < 100ms），与实现对错无关；③ `packages/fushi_engine/test/media/library_agent/library_map_test.dart` 在 POSIX 上种 `D:/Anime/...`，那不是绝对路径，`toStored` 认不出根外文件，`folder` 落空（只在 Linux 节点红）。
- **[x] ① 已修复** — ① 期望值经 `canonicalExternalPath` 取规范形（临时目录不在任何应用根里，按根外路径规范化是对的，产品代码不改）；② `DlsiteClient._reserveSlot` / `BookCatalogHttp._reserveSlot` 读时刻改走 `package:clock`（生产即墙钟），两条测试在 `fake_async` 虚拟时间里断言排出来的时刻恰好相隔一个间隔，不再依赖墙钟阈值；③ 视频目录用本平台绝对路径（Windows `D:/Anime`、POSIX `/Anime`）。
- **[x] ② 已加自动化测试** — 即上面三处用例本身（改成确定性断言）。
- **备注**：`NyaaClient` 的限速走单调时钟并有「醒来改记实际放行时刻」，没有墙钟阈值测试，不在本单范围。
