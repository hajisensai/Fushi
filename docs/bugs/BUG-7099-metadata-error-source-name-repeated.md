## BUG-7099 · 资料源报错里源名写两遍（AniList AniList …）
- **报告**：2027-01-02（审查 #6396 时发现，同类盘点后扩大）
- **真实性**：✅ 真 bug。异常的 `message` 有的自带源名、有的不带（如 `packages/fushi_engine/lib/media/metadata/books/book_catalog.dart` 的超时 / 网络错误），调用方各自再拼：`book_metadata_scraper.dart` 对书目源一律再加一次，出来就是「AniList AniList search HTTP 503」；`book_art_scrape_service.dart` 的横幅摘要、音乐页与控制通道的 DLsite 提示同样重复；DLsite / MangaBaka 另有 8 处复制的 `startsWith(源名)` 判断。
- **[x] ① 已修复** — `DlsiteException`、`MangaBakaException`、`BookCatalogException` 只存 `reason`（不带源名），`message` 由类统一加源名；调用方要么直接用 `message`，要么在自己已经写明源名的文案里用 `reason`，8 处判断全部删除。
- **[x] ② 已加自动化测试** — `fushi/test/media/metadata/book_art_scrape_service_test.dart`、`fushi/test/media/metadata/book_catalog_sources_scrape_test.dart`、`fushi/test/ops/ctl_music_routes_test.dart` 断言完整文案。
