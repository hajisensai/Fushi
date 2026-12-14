## BUG-5659 · drag-playlist-ext-duplicate
- **报告**：2026-12-01（用户：架构重构 E1 遗留，代理登记）
- **真实性**：✅ 真问题（同一判据两份）。`fushi/lib/src/media/drag_drop/drop_classification.dart:63` 的 `kDragPlaylistExtensions = {'m3u8', 'm3u'}`（不带点）与引擎 `packages/fushi_engine/lib/media/media_extensions.dart:199` 的 `kPlaylistManifestExtensions = {'.m3u8', '.m3u'}`（带点）是同一张播放清单白名单。E1 把扫描引擎改为只认引擎那份；拖放分类仍用 app 那份，两边可能漂移（加 `.pls` 之类时只改一边）。
- **[x] ① 已修复** — 盘点出三张手抄表：`kDragPlaylistExtensions`（= 引擎 `kPlaylistManifestExtensions`）、`kDragVideoExtensions`（= 引擎 `kVideoExtensions`）、`kDragAudioExtensions`（= `AudiobookStorage.audioExtensions`）。三张都改成引擎那份的不带点视图（`_withoutDot` / `AudiobookStorage.audioExtensionsNoDot`），不再有第二份内容；IPTV 清单选择器的 `{'m3u', 'm3u8'}` 也改用同一份。
- **[x] ② 已加自动化测试** — `fushi/test/media/drag_drop/drop_classification_test.dart`：拖放三张表 = 引擎表的不带点视图；守卫扫 `fushi/lib` 的纯字面量 `<String>{…}`，与上述任一张引擎表同内容即红。
- **备注**：
