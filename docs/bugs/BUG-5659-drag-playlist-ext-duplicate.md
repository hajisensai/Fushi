## BUG-5659 · drag-playlist-ext-duplicate
- **报告**：2026-12-01（用户：架构重构 E1 遗留，代理登记）
- **真实性**：✅ 真问题（同一判据两份）。`fushi/lib/src/media/drag_drop/drop_classification.dart:63` 的 `kDragPlaylistExtensions = {'m3u8', 'm3u'}`（不带点）与引擎 `packages/fushi_engine/lib/media/media_extensions.dart:199` 的 `kPlaylistManifestExtensions = {'.m3u8', '.m3u'}`（带点）是同一张播放清单白名单。E1 把扫描引擎改为只认引擎那份；拖放分类仍用 app 那份，两边可能漂移（加 `.pls` 之类时只改一边）。
- **[ ] ① 未修复** — 根本方案：删 `kDragPlaylistExtensions`，拖放分类改用 `kPlaylistManifestExtensions`（按带点扩展名比较），盘点 `drop_classification.dart` 里其余不带点的扩展名表是否同样与引擎 `media_extensions.dart` 重复，一并收编。
- **[ ] ② 未加自动化测试** — 修复时补守卫：`fushi/lib` 不得再声明与引擎扩展名表同内容的集合。
- **备注**：
