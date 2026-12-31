## BUG-6970 · audiobook-numeric-dir-leaks-after-release
- **报告**：2026-12-31（develop 全量 `release.yml` 在 ef5be07d5 上红：`audiobookshelf_stream_service_test.dart`「正文 EPUB 落库后持久化失败」持久根下多留了 `67813426`）
- **真实性**：✅ 真 bug。有声书持久目录名是书键的 8 位十六进制哈希，约 2.3%（(10/16)^8）恰好是纯数字。`packages/fushi_core/lib/src/database/managed_file_ledger.dart` 的 `_dropUnprovenAudiobooks` 在**每个进程**的第一轮排空前都把「纯数字名、没有派生引用」的行当成旧版误登记的用户目录（`20240315`，BUG-6440）删掉账本行、不碰磁盘。释放之后引用本来就没了，所以导入失败交回的、删书后还没回收就退出的，下一次第一轮就丢掉待删；对账扫描也不收纯数字名，目录永久留在盘上。测试里书键带毫秒时刻，所以偶发
- **[x] ① 已修复** — 分得开两者的是进账本的时间，不是名字：存量「核对过一次」记进段完成账本 `schema_migration_segments`（`d3/audiobook_ownership`，不改 schema，设备本地），`discard` 也先核对再入账。核对过的库里，待删的派生形状目录留给回收器；第一次核对照旧只清账本行、不碰磁盘
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/foundation/managed_file_keeper_test.dart`「派生出来恰好是纯数字名的持久目录」三条（交回后第一轮、删书后重启、旧版登记的用户同形目录仍不删）
- **备注**：修复之前已经漏下的纯数字目录，与用户按日期命名的目录分不开，不自动清。升级后第一次核对时还待删的纯数字目录同样只清账本行
