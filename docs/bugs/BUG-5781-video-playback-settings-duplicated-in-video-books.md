## BUG-5781 · video-playback-settings-duplicated-in-video-books
- **报告**：2026-12-02（第 3 批 F5b 实现方自查；P0 表注释已点名）
- **真实性**：✅ 真重复。`video_books.delay_ms` / `secondary_delay_ms` / `secondary_subtitle_source` / `audio_track_id`（`packages/fushi_core/lib/src/database/tables.dart` VideoBooks）与 F5b 的 `video_playback_settings` 同名四字段（`packages/fushi_core/lib/src/database/batch3_tables.dart`）存的是同一件事：本机播放读行列，互联 LWW 读表，两边靠写穿保持一致（`packages/fushi_engine/lib/media/video/video_book_repository.dart` 的系列级写入逐成员盖戳、`packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart` 的 `putVideoPlayback` 写穿行值）。两份真相，任何一处只写一边就会分叉。
- **[ ] ① 未修复** — 根本解：删掉 `video_books` 这四列，读写全部改走 `VideoPlaybackSettingsStore`（本机播放、远端播放、互联 host 同一张表），v183 段里把行列值并进表（表里已有带戳值的保留表值）。要动 `tables.dart` + build_runner、约 40 个读写点与同步 / 备份规则，属第 3 批单次升级内的结构改动，需与 b3-tables 锁持有方协调后一次做完。
- **[ ] ② 未加自动化测试** — 修复时补：迁移金样（行列值并入表）、守卫「`video_books` 不再有这四列」、本机播放与互联读到同一值。
- **备注**：F5b PR 只把偏好键族搬进表，未动 `video_books` 列，所以这份重复在 v182 就存在（行列 + 偏好键），F5b 只是把偏好键那一份换成了表。
