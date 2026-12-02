-- v182 发版 fixture 的种子（设计 §7.1）。由 tool/db_fixture/dump_release_fixture.dart 在
-- v3.4.2 的 fushi_core 新装库上、一个事务里、外键开着执行；之后 PRAGMA foreign_key_check
-- 必须为空。写的是 v182 的磁盘形态本身（原始 SQL，不经仓库 API）。改完重跑工具重新生成
-- packages/fushi_core/test/fixtures/v182_release.sql，不手改 fixture。
--
-- 行按「设备」分组，对应 packages/fushi_core/test/migration_v183/support/fixture_db.dart 的
-- FixtureDevice（各根的绝对路径以那里为准）。一个库里混着三种设备的路径是故意的：迁移按
-- 测试给的开库上下文（根表 + legacyHints）判归属，同一份种子既覆盖「命中本机根」，也覆盖
-- 「别的设备 / 旧容器的路径」。uid / key 里的 win / and / ios / ext 标记就是分组。
--
-- Windows 设备（FixtureDevice.windows）：
--   documents  C:\Users\fx\Documents\Fushi
--   support    C:\Users\fx\AppData\Roaming\app.fushi.reader\Fushi
--   appCache   C:\Users\fx\AppData\Local\app.fushi.reader\cache
--   downloads  D:\Downloads\Fushi              （偏好 download_save_root 的值）
--   来源根     media_sources 1..7（见下）
-- Android 设备（FixtureDevice.android）：
--   documents  /data/user/0/app.fushi.reader/app_flutter   （/data/data/... 是同一目录的别名）
--   support    /data/user/0/app.fushi.reader/files
--   androidAltDocuments /storage/emulated/0/Android/data/app.fushi.reader/files
-- iOS 设备（FixtureDevice.ios）：当前容器 UUID 2B2B...，旧容器 UUID 1A1A...（升级换 UUID）
--   documents  /var/mobile/Containers/Data/Application/2B2B2B2B-0000-4000-8000-000000000002/Documents
--   support    /var/mobile/Containers/Data/Application/2B2B2B2B-0000-4000-8000-000000000002/Library/Application Support
-- 时刻：毫秒列用 1764000000000 附近；drift DateTimeColumn（epub_books.completed_at、
-- video_books.completed_at）存 Unix 秒。

-- ── Profile ─────────────────────────────────────────────────────────────
INSERT INTO profiles (id, name, uid, created_at, updated_at) VALUES
  (1, 'Default', '0193a000-0000-7000-8000-00000000000a', 1764000000000, 1764000000000),
  (2, 'Study', '0193a000-0000-7000-8000-00000000000b', 1764000000000, 1764000100000);

-- ── 来源 ────────────────────────────────────────────────────────────────
INSERT INTO media_sources (id, label, media_kind, transport, root_path, config_json, media_count, last_scanned_at, created_at, sort_order) VALUES
  (1, 'Anime', 'video', 'local', 'D:\Media\Anime', NULL, 3, 1764000000000, 1764000000000, 0),
  (2, 'Novels', 'book', 'local', 'D:\Books', NULL, 1, 1764000000000, 1764000000000, 1),
  (3, 'Music', 'music', 'local', 'D:\Music', NULL, 2, 1764000000000, 1764000000000, 2),
  (4, 'Games', 'game', 'local', 'D:\Games', NULL, 1, 1764000000000, 1764000000000, 3),
  (5, 'Audiobooks', 'audiobook', 'local', 'E:\Audiobooks', NULL, 1, 1764000000000, 1764000000000, 4),
  (6, 'Manga', 'manga', 'local', 'D:\Manga', NULL, 1, 1764000000000, 1764000000000, 5),
  -- 嵌在来源 1 里面的来源：最长前缀优先（来源根比另一个来源根长时取长的）。
  (7, 'Movies', 'video', 'local', 'D:\Media\Anime\Movies', NULL, 1, 1764000000000, 1764000000000, 6);
INSERT INTO music_auto_source_dismissals (owner_source_id, root_path, dismissed_at) VALUES
  (3, 'D:\Music\Rips', 1764000000000);

-- ── 书 / 漫画 ───────────────────────────────────────────────────────────
INSERT INTO epub_books (book_key, uid, title, author, cover_path, epub_path, extract_dir, chapter_count, chapters_json, toc_json, source_metadata, imported_at, local_added_at, language, format, manga_reading_mode, completed_at, source_id, isbn) VALUES
  -- documents 根下的本地书（Windows 反斜杠）
  ('b-win-epub', 'u-b-win-epub', 'Win Book', 'A', 'C:\Users\fx\Documents\Fushi\books\b-win-epub\cover.jpg', 'C:\Users\fx\Documents\Fushi\books\b-win-epub\book.epub', 'C:\Users\fx\Documents\Fushi\books\b-win-epub\extracted', 2, '[]', NULL, NULL, 1764000000000, 1764000000000, 'ja', 'epub', NULL, NULL, NULL, NULL),
  -- 大小写与盘符写法不同（Windows 大小写不敏感）
  ('b-win-case', 'u-b-win-case', 'Win Case', NULL, NULL, 'c:\users\FX\documents\fushi\books\b-win-case\book.epub', 'c:\users\FX\documents\fushi\books\b-win-case\extracted', 1, '[]', NULL, NULL, 1764000000000, 1764000000000, 'ja', 'epub', NULL, NULL, NULL, NULL),
  -- 来源 2 里的书
  ('b-src-epub', 'u-b-src-epub', 'Source Book', NULL, NULL, 'D:\Books\Novel\a.epub', 'C:\Users\fx\Documents\Fushi\books\b-src-epub\extracted', 3, '[]', NULL, NULL, 1764000000000, 1764000000000, 'ja', 'epub', NULL, NULL, 2, NULL),
  -- 外部路径（不在任何根 / 来源下）
  ('b-ext-epub', 'u-b-ext-epub', 'External Book', NULL, NULL, 'F:\Elsewhere\book.epub', 'C:\Users\fx\Documents\Fushi\books\b-ext-epub\extracted', 1, '[]', NULL, NULL, 1764000000000, 1764000000000, 'ja', 'epub', NULL, NULL, NULL, NULL),
  -- Android：documents 本名 / /data/data 别名 / 落选书库根
  ('b-and-epub', 'u-b-and-epub', 'Android Book', NULL, '/data/user/0/app.fushi.reader/app_flutter/books/b-and-epub/cover.png', '/data/user/0/app.fushi.reader/app_flutter/books/b-and-epub/book.epub', '/data/user/0/app.fushi.reader/app_flutter/books/b-and-epub/extracted', 1, '[]', NULL, NULL, 1764000000000, 1764000000000, 'ja', 'epub', NULL, NULL, NULL, NULL),
  ('b-and-alias', 'u-b-and-alias', 'Android Alias', NULL, NULL, '/data/data/app.fushi.reader/app_flutter/books/b-and-alias/book.epub', '/data/data/app.fushi.reader/app_flutter/books/b-and-alias/extracted', 1, '[]', NULL, NULL, 1764000000000, 1764000000000, 'ja', 'epub', NULL, NULL, NULL, NULL),
  ('b-and-alt', 'u-b-and-alt', 'Android Stray', NULL, NULL, '/storage/emulated/0/Android/data/app.fushi.reader/files/books/b-and-alt/book.epub', '/storage/emulated/0/Android/data/app.fushi.reader/files/books/b-and-alt/extracted', 1, '[]', NULL, NULL, 1764000000000, 1764000000000, 'ja', 'epub', NULL, NULL, NULL, NULL),
  -- iOS：旧容器 UUID（升级换容器）/ 当前容器带 /private 前缀
  ('b-ios-old', 'u-b-ios-old', 'iOS Old Container', NULL, '/var/mobile/Containers/Data/Application/1A1A1A1A-0000-4000-8000-000000000001/Documents/books/b-ios-old/cover.jpg', '/var/mobile/Containers/Data/Application/1A1A1A1A-0000-4000-8000-000000000001/Documents/books/b-ios-old/book.epub', '/var/mobile/Containers/Data/Application/1A1A1A1A-0000-4000-8000-000000000001/Documents/books/b-ios-old/extracted', 1, '[]', NULL, NULL, 1764000000000, 1764000000000, 'ja', 'epub', NULL, NULL, NULL, NULL),
  ('b-ios-priv', 'u-b-ios-priv', 'iOS Private Prefix', NULL, NULL, '/private/var/mobile/Containers/Data/Application/2B2B2B2B-0000-4000-8000-000000000002/Documents/books/b-ios-priv/book.epub', '/private/var/mobile/Containers/Data/Application/2B2B2B2B-0000-4000-8000-000000000002/Documents/books/b-ios-priv/extracted', 1, '[]', NULL, NULL, 1764000000000, 1764000000000, 'ja', 'epub', NULL, NULL, NULL, NULL),
  -- 有声书绑定的正文书：epub 一本、漫画一本（I1 两本都是 text_binding = book，格式只看 epub_books.format）
  ('b-audio-epub', 'u-b-audio-epub', 'Audio Novel', NULL, NULL, 'C:\Users\fx\Documents\Fushi\books\b-audio-epub\book.epub', 'C:\Users\fx\Documents\Fushi\books\b-audio-epub\extracted', 5, '[]', NULL, NULL, 1764000000000, 1764000000000, 'ja', 'epub', NULL, NULL, NULL, NULL),
  ('m-audio-manga', 'u-m-audio-manga', 'Audio Manga', NULL, NULL, 'C:\Users\fx\Documents\Fushi\manga\m-audio-manga', 'C:\Users\fx\Documents\Fushi\manga\m-audio-manga', 1, '[]', NULL, NULL, 1764000000000, 1764000000000, 'ja', 'manga', 'rtl', NULL, NULL, NULL),
  -- L1：本地单卷（书级进度 → 章状态 fushi:volume；已读完 → read_at）
  ('m-local', 'u-m-local', 'Local Volume', NULL, NULL, 'D:\Manga\Vol1.cbz', 'C:\Users\fx\Documents\Fushi\manga\m-local', 1, '[]', NULL, NULL, 1764000000000, 1764000000000, 'ja', 'manga', 'rtl', 1764000500, 6, NULL),
  -- L1：Mihon 章节式条目（真实 v3 描述符；书级行是「上一章读到哪」的派生副本，直接删）
  ('m-chapters', 'u-m-chapters', 'Chaptered Online', NULL, NULL, 'C:\Users\fx\Documents\Fushi\manga\m-chapters', 'C:\Users\fx\Documents\Fushi\manga\m-chapters', 2, '[]', NULL, '{"type":"hibiki-online-manga","version":3,"runtime":"mihon","extensionPackage":"eu.kanade.tachiyomi.extension.ja.example","sourceId":"1234567890","series":{"key":"/manga/chaptered-1","title":"Chaptered Online","raw":{}},"chapters":[{"key":"ch-2","name":"Ch. 2","number":2},{"key":"ch-1","name":"Ch. 1","number":1}],"currentChapterIndex":0,"subscribed":false,"autoDownload":false}', 1764000000000, 1764000000000, 'ja', 'manga', 'rtl', NULL, NULL, NULL),
  -- L1：互联章节式条目（真实 v3 描述符，series.raw.chaptered = true；书级行直接删）
  ('m-online', 'u-m-online', 'Online Series', NULL, NULL, 'C:\Users\fx\Documents\Fushi\manga\m-online', 'C:\Users\fx\Documents\Fushi\manga\m-online', 0, '[]', NULL, '{"type":"hibiki-online-manga","version":3,"runtime":"interconnect","extensionPackage":"fushi.interconnect","sourceId":"library","series":{"key":"host-series-1","title":"Online Series","raw":{"bookKey":"host-series-1","title":"Online Series","chaptered":true}},"chapters":[{"key":"https://example.org/series/1/ch/2","name":"2"}],"currentChapterIndex":0,"subscribed":false,"autoDownload":false}', 1764000000000, 1764000000000, 'ja', 'manga', 'rtl', NULL, NULL, NULL),
  -- L1：互联单卷，没有章状态（书级行 → 它唯一那一章，章 key = 对端 bookKey）
  ('m-single', 'u-m-single', 'Interconnect Single', NULL, NULL, 'C:\Users\fx\Documents\Fushi\manga\m-single', 'C:\Users\fx\Documents\Fushi\manga\m-single', 1, '[]', NULL, '{"type":"hibiki-online-manga","version":3,"runtime":"interconnect","extensionPackage":"fushi.interconnect","sourceId":"library","series":{"key":"host-vol-9","title":"Interconnect Single","raw":{"bookKey":"host-vol-9","title":"Interconnect Single"}},"chapters":[{"key":"host-vol-9","name":"","raw":{"bookKey":"host-vol-9"}}],"currentChapterIndex":0,"subscribed":false,"autoDownload":false}', 1764000000000, 1764000000000, 'ja', 'manga', 'rtl', NULL, NULL, NULL),
  -- L1：互联单卷，章状态比书级行旧（v182 云同步落地只写书级行）→ 书级行胜出
  ('m-single-cloud', 'u-m-single-cloud', 'Interconnect Cloud', NULL, NULL, 'C:\Users\fx\Documents\Fushi\manga\m-single-cloud', 'C:\Users\fx\Documents\Fushi\manga\m-single-cloud', 1, '[]', NULL, '{"type":"hibiki-online-manga","version":3,"runtime":"interconnect","extensionPackage":"fushi.interconnect","sourceId":"library","series":{"key":"host-vol-10","title":"Interconnect Cloud","raw":{"bookKey":"host-vol-10","title":"Interconnect Cloud"}},"chapters":[{"key":"host-vol-10","name":"","raw":{"bookKey":"host-vol-10"}}],"currentChapterIndex":0,"subscribed":false,"autoDownload":false}', 1764000000000, 1764000000000, 'ja', 'manga', 'rtl', NULL, NULL, NULL),
  -- L1：互联单卷，章状态不比书级行旧 → 书级行删，章状态留下（-1 = 无精确偏移，收成 0）
  ('m-single-synced', 'u-m-single-synced', 'Interconnect Synced', NULL, NULL, 'C:\Users\fx\Documents\Fushi\manga\m-single-synced', 'C:\Users\fx\Documents\Fushi\manga\m-single-synced', 1, '[]', NULL, '{"type":"hibiki-online-manga","version":3,"runtime":"interconnect","extensionPackage":"fushi.interconnect","sourceId":"library","series":{"key":"host-vol-11","title":"Interconnect Synced","raw":{"bookKey":"host-vol-11","title":"Interconnect Synced"}},"chapters":[{"key":"host-vol-11","name":"","raw":{"bookKey":"host-vol-11"}}],"currentChapterIndex":0,"subscribed":false,"autoDownload":false}', 1764000000000, 1764000000000, 'ja', 'manga', 'rtl', NULL, NULL, NULL),
  -- L1：互联单卷停在第 0 页：v182 阅读器同一事务先写书级 (0, 0)、再写章状态 (0, -1 = 无精确偏移)
  ('m-single-zero', 'u-m-single-zero', 'Interconnect Page Zero', NULL, NULL, 'C:\Users\fx\Documents\Fushi\manga\m-single-zero', 'C:\Users\fx\Documents\Fushi\manga\m-single-zero', 1, '[]', NULL, '{"type":"hibiki-online-manga","version":3,"runtime":"interconnect","extensionPackage":"fushi.interconnect","sourceId":"library","series":{"key":"host-vol-12","title":"Interconnect Page Zero","raw":{"bookKey":"host-vol-12","title":"Interconnect Page Zero"}},"chapters":[{"key":"host-vol-12","name":"","raw":{"bookKey":"host-vol-12"}}],"currentChapterIndex":0,"subscribed":false,"autoDownload":false}', 1764000000000, 1764000000000, 'ja', 'manga', 'rtl', NULL, NULL, NULL),
  -- L1：互联单卷被「重置阅读状态」过：v182 的重置只写书级 (0, -1)，章状态还是重置前的（含读完标记）
  ('m-single-reset', 'u-m-single-reset', 'Interconnect Reset', NULL, NULL, 'C:\Users\fx\Documents\Fushi\manga\m-single-reset', 'C:\Users\fx\Documents\Fushi\manga\m-single-reset', 1, '[]', NULL, '{"type":"hibiki-online-manga","version":3,"runtime":"interconnect","extensionPackage":"fushi.interconnect","sourceId":"library","series":{"key":"host-vol-13","title":"Interconnect Reset","raw":{"bookKey":"host-vol-13","title":"Interconnect Reset"}},"chapters":[{"key":"host-vol-13","name":"","raw":{"bookKey":"host-vol-13"}}],"currentChapterIndex":0,"subscribed":false,"autoDownload":false}', 1764000000000, 1764000000000, 'ja', 'manga', 'rtl', NULL, NULL, NULL);

INSERT INTO reader_positions (id, book_uid, section_index, norm_char_offset, char_offset, updated_at) VALUES
  (1, 'u-b-win-epub', 1, 120, 130, 1764000100000),
  (2, 'u-m-local', 17, 0, 450, 1764000200000),
  (3, 'u-m-chapters', 4, 0, 0, 1764000300000),
  (4, 'u-m-online', 2, 0, 999, 1764000300000),
  (5, 'u-m-single', 8, 0, 120, 1764000400000),
  (6, 'u-m-single-cloud', 9, 0, 0, 1764000450000),
  (7, 'u-m-single-synced', 2, 0, 0, 1764000550000),
  (8, 'u-m-single-zero', 0, 0, 0, 1764000700000),
  (9, 'u-m-single-reset', 0, 0, -1, 1764000800000);
INSERT INTO manga_chapter_states (book_uid, chapter_key, last_page, last_fraction, page_count, read_at, updated_at) VALUES
  ('u-m-chapters', 'ch-1', 30, 1000, 30, 1764000250000, 1764000250000),
  ('u-m-chapters', 'ch-2', 4, 133, 30, NULL, 1764000300000),
  ('u-m-online', 'https://example.org/series/1/ch/2', 2, 999, 20, NULL, 1764000300000),
  ('u-m-single-cloud', 'host-vol-10', 3, -1, 40, NULL, 1764000100000),
  -- v182 阅读器翻页模式写章状态恒 -1（无精确偏移），与书级行 (页, 0) 同一事务
  ('u-m-single-synced', 'host-vol-11', 5, -1, 40, NULL, 1764000600000),
  ('u-m-single-zero', 'host-vol-12', 0, -1, 40, NULL, 1764000700000),
  ('u-m-single-reset', 'host-vol-13', 39, -1, 40, 1764000150000, 1764000150000);

-- ── 有声书（I1 三种形态 + 配对行；I2 播放状态）───────────────────────────
INSERT INTO audiobooks (id, book_key, audio_root, audio_paths_json, alignment_format, alignment_path, health_kind_raw, match_rate_pct, health_measured_at, health_reason, follow_audio) VALUES
  (1, 'b-audio-epub', 'C:\Users\fx\Documents\Fushi\audiobooks\b-audio-epub', '["C:\\Users\\fx\\Documents\\Fushi\\audiobooks\\b-audio-epub\\01.m4a","C:\\Users\\fx\\Documents\\Fushi\\audiobooks\\b-audio-epub\\02.m4a"]', 'srt', 'C:\Users\fx\Documents\Fushi\audiobooks\b-audio-epub\align.srt', 'good', 97, 1764000000000, NULL, 0),
  (2, 'm-audio-manga', 'E:\Audiobooks\MangaDrama', '["E:\\Audiobooks\\MangaDrama\\track.mp3"]', 'srt', 'C:\Users\fx\Documents\Fushi\audiobooks\m-audio-manga\align.srt', NULL, NULL, NULL, NULL, NULL);
INSERT INTO srt_books (id, uid, title, author, audio_root, audio_paths_json, srt_path, cover_path, imported_at, local_added_at, book_key, language) VALUES
  -- 独立字幕书（standalone_srt）
  (1, 'srt-solo', 'Solo Drama', NULL, 'C:\Users\fx\Documents\Fushi\srt_books\srt-solo', '["C:\\Users\\fx\\Documents\\Fushi\\srt_books\\srt-solo\\a.mp3"]', 'C:\Users\fx\Documents\Fushi\srt_books\srt-solo\a.srt', 'C:\Users\fx\Documents\Fushi\srt_books\srt-solo\cover.jpg', 1764000000000, 1764000000000, '', 'ja'),
  -- epub 有声书的配对行（epub_backed_srt_book.dart：srtbook_epub_<bookKey>）
  (2, 'srtbook_epub_b-audio-epub', 'Audio Novel', NULL, 'C:\Users\fx\Documents\Fushi\audiobooks\b-audio-epub', '["C:\\Users\\fx\\Documents\\Fushi\\audiobooks\\b-audio-epub\\01.m4a","C:\\Users\\fx\\Documents\\Fushi\\audiobooks\\b-audio-epub\\02.m4a"]', 'C:\Users\fx\Documents\Fushi\audiobooks\b-audio-epub\align.srt', NULL, 1764000000000, 1764000000000, 'b-audio-epub', 'ja');

-- ── 视频 ────────────────────────────────────────────────────────────────
INSERT INTO video_books (video_grouping_mode, book_uid, title, video_path, language, subtitle_source, secondary_subtitle_source, subtitle_format, embedded_subtitle_track, cover_path, last_position_ms, last_played_at, imported_at, local_added_at, playlist_json, current_episode, audio_track_id, delay_ms, secondary_delay_ms, completed_at, source_id, stream_spec_json) VALUES
  -- documents 根下的本地视频：本地字幕 / 内嵌副字幕 / 有进度 / 已看完（completed_at 秒）
  (NULL, 'v-win-local', 'Local Movie', 'C:\Users\fx\Documents\Fushi\videos\v-win-local\movie.mkv', 'ja', 'C:\Users\fx\Documents\Fushi\video_subtitles\v-win-local.ass', 'embedded:2', 'ass', NULL, 'C:\Users\fx\Documents\Fushi\video_covers\v-win-local.jpg', 3600000, 1764000600000, 1764000000000, 1764000000000, NULL, 0, '1', 250, NULL, 1764000600, NULL, NULL),
  -- 来源 1 的视频：字幕关掉（off:），没有封面（E5 封面作业），进度没有时刻（last_played_at NULL）
  ('series', 'v-src-ep', 'Show Ep1', 'D:\Media\Anime\Show\S01E01.mkv', 'ja', 'off:', NULL, NULL, NULL, NULL, 90000, NULL, 1764000000000, 1764000000000, NULL, 0, NULL, 0, NULL, NULL, 1, NULL),
  -- 来源 1 的多集播放列表（playlist_json 每集带 positionMs），一集在来源 7（嵌套来源）下
  ('series', 'v-src-playlist', 'Show Season', 'D:\Media\Anime\Show\S01E02.mkv', 'ja', 'embedded:0', NULL, NULL, 0, 'C:\Users\fx\Documents\Fushi\video_covers\v-src-playlist.jpg', 45000, 1764000700000, 1764000000000, 1764000000000, '[{"title":"E02","path":"D:\\Media\\Anime\\Show\\S01E02.mkv","positionMs":45000},{"title":"E03","path":"D:\\Media\\Anime\\Show\\S01E03.mkv","positionMs":0},{"title":"Movie","path":"D:\\Media\\Anime\\Movies\\movie.mkv","positionMs":12000}]', 0, NULL, 0, NULL, NULL, 1, NULL),
  -- 来源 7（嵌套在来源 1 里）
  (NULL, 'v-src-nested', 'Nested Movie', 'D:\Media\Anime\Movies\movie2.mkv', 'ja', NULL, NULL, NULL, NULL, NULL, 0, NULL, 1764000000000, 1764000000000, NULL, 0, NULL, 0, NULL, NULL, 7, NULL),
  -- 外部路径视频（不在任何根 / 来源）
  (NULL, 'v-ext', 'External Clip', 'G:\Clips\clip.mp4', 'ja', 'G:\Clips\clip.srt', NULL, 'srt', NULL, NULL, 0, NULL, 1764000000000, 1764000000000, NULL, 0, NULL, 0, NULL, NULL, NULL, NULL),
  -- 流媒体（http(s)）
  (NULL, 'v-http', 'Stream', 'https://media.example.org/hls/master.m3u8', 'ja', NULL, NULL, NULL, NULL, NULL, 15000, 1764000800000, 1764000000000, 1764000000000, NULL, 0, NULL, 0, NULL, NULL, NULL, '{"kind":"hls"}'),
  -- Android content://
  (NULL, 'v-and-content', 'SAF Video', 'content://com.android.externalstorage.documents/document/primary%3AMovies%2Fa.mp4', 'ja', '/data/user/0/app.fushi.reader/app_flutter/video_subtitles/v-and-content.srt', NULL, 'srt', NULL, '/data/data/app.fushi.reader/app_flutter/video_covers/v-and-content.jpg', 5000, 1764000900000, 1764000000000, 1764000000000, NULL, 0, NULL, 0, NULL, NULL, NULL, NULL),
  -- iOS 旧容器里的视频
  (NULL, 'v-ios-old', 'iOS Video', '/var/mobile/Containers/Data/Application/1A1A1A1A-0000-4000-8000-000000000001/Documents/videos/v-ios-old/a.mp4', 'ja', NULL, NULL, NULL, NULL, '/var/mobile/Containers/Data/Application/1A1A1A1A-0000-4000-8000-000000000001/Documents/video_covers/v-ios-old.jpg', 0, NULL, 1764000000000, 1764000000000, NULL, 0, NULL, 0, NULL, NULL, NULL, NULL);
INSERT INTO video_file_specs (file_path, file_size_bytes, file_modified_at, probed_at, probe_version, duration_ms) VALUES
  ('D:\Media\Anime\Show\S01E01.mkv', 734003200, 1763000000000, 1764000000000, 3, 1440000),
  ('C:\Users\fx\Documents\Fushi\videos\v-win-local\movie.mkv', 2147483648, 1763000000000, 1764000000000, 3, 7200000);
INSERT INTO anidb_file_identities (ed2k, file_size, anidb_file_id, anidb_anime_id, anidb_episode_id, episode_number, file_path, file_modified_at, resolved_at, updated_at) VALUES
  ('0123456789abcdef0123456789abcdef', 734003200, 11, 22, 33, '1', 'D:\Media\Anime\Show\S01E01.mkv', 1763000000000, 1764000000000, 1764000000000);

-- ── 合集 / 图片 / 刮削 ──────────────────────────────────────────────────
INSERT INTO media_collections (id, source_folder_path, name, collection_type, cover_source, cover_path, sort_order, created_at) VALUES
  (1, 'D:\Media\Anime\Show', 'Show', 'series', 'custom', 'C:\Users\fx\Documents\Fushi\collection_covers\1.jpg', 0, 1764000000000);
INSERT INTO media_collection_items (collection_id, media_type, entry_key, sort_index) VALUES
  (1, 'video', 'v-src-ep', 0),
  (1, 'video', 'v-src-playlist', 1);
INSERT INTO media_images (id, collection_id, book_uid, kind, position, path, source_url) VALUES
  (1, 1, NULL, 'poster', 0, 'C:\Users\fx\Documents\Fushi\media_images\c1-poster.jpg', 'https://img.example.org/p.jpg'),
  (2, NULL, 'v-win-local', 'fanart', 0, 'C:\Users\fx\Documents\Fushi\media_images\v-win-local-fanart.jpg', NULL);
INSERT INTO item_images (media_type, entry_key, kind, position, path, source_url) VALUES
  ('book', 'b-win-epub', 'cover', 0, 'C:\Users\fx\Documents\Fushi\item_images\b-win-epub.jpg', NULL);
INSERT INTO collection_relations (id, collection_id, book_uid, relation_type, sort_index, target_collection_id, target_book_uid, source, subject_id, title, cover_url, cover_path) VALUES
  (1, 1, NULL, 'sequel', 0, NULL, NULL, 'anilist', '1001', 'Show 2', 'https://img.example.org/s2.jpg', 'C:\Users\fx\Documents\Fushi\relation_covers\1001.jpg');
INSERT INTO collection_scrape_meta (collection_id, source, subject_id, title, backdrop_path, scraped_at) VALUES
  (1, 'anilist', '1000', 'Show', 'C:\Users\fx\Documents\Fushi\backdrops\1.jpg', 1764000000000);

-- ── 打开历史（snapshot_json 里的 imageUrl 是 file URI）──────────────────
INSERT INTO media_open_history (media_type, media_source, media_id, opened_at, position, duration, snapshot_json) VALUES
  ('video', 'video_fushi', 'v-win-local', 1764000600000, 3600, 7200, '{"title":"Local Movie","imageUrl":"file:///C:/Users/fx/Documents/Fushi/video_covers/v-win-local.jpg"}'),
  ('book', 'reader_fushi', 'b-and-epub', 1764000500000, 0, 0, '{"title":"Android Book","imageUrl":"file:///data/user/0/app.fushi.reader/app_flutter/books/b-and-epub/cover.png"}'),
  ('video', 'web_video', 'https://www.example.org/watch?v=1', 1764000400000, 10, 600, '{"title":"Web","imageUrl":"https://img.example.org/t.jpg"}');

-- ── 音乐（软删一首）─────────────────────────────────────────────────────
INSERT INTO music_tracks (track_uid, source_id, path, path_key, title, file_mtime_at, file_size, added_at, deleted_at) VALUES
  ('t-live', 3, 'D:\Music\Album\01.flac', 'd:/music/album/01.flac', 'Track 1', 1763000000000, 31457280, 1764000000000, NULL),
  ('t-deleted', 3, 'D:\Music\Album\02.flac', 'd:/music/album/02.flac', 'Track 2', 1763000000000, 30457280, 1764000000000, 1764000900000);

-- ── 游戏（来源扫描索引借用书的键族）───────────────────────────────────────
INSERT INTO galgames (id, name, exe_path, language, workdir, launch_args, cover_path, added_at) VALUES
  ('g-1', 'Visual Novel', 'D:\Games\VN\vn.exe', 'ja', 'D:\Games\VN', '-windowed --lang=ja', 'C:\Users\fx\Documents\Fushi\game_covers\g-1.jpg', 1764000000000);

-- ── 下载管线 ────────────────────────────────────────────────────────────
INSERT INTO video_download_jobs (job_id, resource_provider, selected_resource_id, magnet_uri, media_kind, title, backend_kind, fingerprint, target_source_id, collection_id, observed_save_path, lifecycle, stage, created_at, updated_at) VALUES
  ('job-1', 'nyaa', 'r-1', 'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567', 'anime', 'Show', 'builtin', 'fp-1', 1, 1, 'D:\Downloads\Fushi\Show', 'completed', 'scrape', 1764000000000, 1764000100000);
INSERT INTO video_download_job_files (id, job_id, backend_file_index, original_relative_path, current_relative_path, target_relative_path, final_absolute_path, kind, episode, selected, status, created_at, updated_at) VALUES
  (1, 'job-1', 0, 'Show/S01E01.mkv', 'Show/S01E01.mkv', 'Show/S01E01.mkv', 'D:\Media\Anime\Show\S01E01.mkv', 'video', 1, 1, 'imported', 1764000000000, 1764000100000);
INSERT INTO video_download_job_subtitles (subtitle_id, job_id, job_file_id, provider, language, episode, staged_path, final_path, status, created_at, updated_at) VALUES
  ('sub-1', 'job-1', 1, 'jimaku', 'ja', 1, 'C:\Users\fx\Documents\Fushi\video_subtitles\staging\S01E01.ass', 'C:\Users\fx\Documents\Fushi\video_subtitles\v-src-ep.ass', 'placed', 1764000000000, 1764000100000);

-- ── 偏好（全局）─────────────────────────────────────────────────────────
INSERT INTO preferences (key, value, updated_at) VALUES
  ('active_profile_id', 'i:1', 1764000000000),
  -- D2：路径类偏好键的各种值形态
  ('src:reader_fushi:font_catalog', '{"version":1,"fonts":[{"id":"f1","name":"Mincho","path":"C:\\Users\\fx\\Documents\\Fushi\\custom_fonts\\mincho.ttf"}]}', 1764000000000),
  ('src:reader_fushi:custom_fonts', 's:[{"name":"Mincho","path":"C:\\Users\\fx\\Documents\\Fushi\\custom_fonts\\mincho.ttf","enabled":true}]', 1764000000000),
  ('src:reader_fushi:video_sub_fonts', 's:[{"name":"Gothic","path":"C:\\Users\\fx\\Documents\\Fushi\\custom_fonts\\gothic.otf","enabled":false}]', 1764000000000),
  ('local_audio_dbs', 's:[{"path":"C:\\Users\\fx\\AppData\\Roaming\\app.fushi.reader\\Fushi\\local_audio_1700000000000.db","displayName":"Forvo","enabled":true},{"path":"F:\\Audio\\nhk.db","displayName":"NHK","enabled":true}]', 1764000000000),
  ('audio_source_configs', 'j:[{"kind":"localAudio","enabled":true,"path":"C:\\Users\\fx\\AppData\\Roaming\\app.fushi.reader\\Fushi\\local_audio_1700000000000.db"},{"kind":"remoteAudio","enabled":true,"url":"http://localhost:5050/?term={term}"}]', 1764000000000),
  ('local_audio_db_path', 's:C:\Users\fx\AppData\Roaming\app.fushi.reader\Fushi\local_audio_1600000000000.db', 1764000000000),
  ('galgame_library', 's:[{"id":"legacy-1","name":"Old VN","exePath":"D:\\Games\\Old\\old.exe","workdir":"D:\\Games\\Old","coverPath":"C:\\Users\\fx\\Documents\\Fushi\\game_covers\\legacy-1.jpg"}]', 1764000000000),
  ('video_remote_subtitle', 's:{"r-remote1":"C:\\Users\\fx\\Documents\\Fushi\\video_subtitles\\r-remote1.ass","r-remote2#ep3":"embedded:1","r-remote3":"off:"}', 1764000000000),
  ('video_remote_subtitle_files', 's:{"r-remote1":["C:\\Users\\fx\\Documents\\Fushi\\video_subtitles\\r-remote1.ass","H:\\Subs\\r-remote1.srt"]}', 1764000000000),
  ('download_save_root', 's:D:\Downloads\Fushi', 1764000000000),
  ('download_save_root_history', 'j:["C:\\Users\\fx\\Documents\\Fushi\\anime_downloads\\content","D:\\Downloads\\Fushi"]', 1764000000000),
  -- 外部路径偏好（不改写）
  ('video_mpv_shader_dir', 's:D:\Tools\mpv\shaders', 1764000000000),
  ('audiobook_material_dirs', 'j:["E:\\Audiobooks\\Materials"]', 1764000000000),
  -- I2：有声书播放状态（progress_key = 前缀后的部分：bookKey 或 srt uid）
  ('audiobook_pos_b-audio-epub', 'i:61000', 1764000300000),
  ('audiobook_pos_at_b-audio-epub', 'i:1764000300000', 1764000300000),
  ('audiobook_pos_srt-solo', 'i:12000', 1764000310000),
  ('audiobook_pos_at_srt-solo', 'i:1764000310000', 1764000310000),
  -- 远端有声书（本机没有行）
  ('audiobook_pos_remote-ab-9', 'i:5000', 1764000320000),
  ('audiobook_delay_b-audio-epub', 'i:-350', 1764000330000),
  ('audiobook_delay_at_b-audio-epub', 'i:1764000330000', 1764000330000),
  ('audiobook_speed_b-audio-epub', 'd:1.25', 1764000330000),
  ('audiobook_volume_b-audio-epub', 'd:0.8', 1764000330000),
  -- follow 偏好与 audiobooks.follow_audio 列不一致：偏好为准
  ('audiobook_follow_b-audio-epub', 'b:true', 1764000330000),
  ('audiobook_image_pause_m-audio-manga', 'i:4', 1764000330000),
  ('audiobook_health_overlay_b-audio-epub', 'b:true', 1764000330000),
  -- 解码失败的值（计数、丢弃，不抛）
  ('audiobook_speed_srt-solo', 's:fast', 1764000330000),
  -- I1：srt_book_* 状态键（后缀 = srt uid；第二条的行已不存在 → 删）
  ('srt_book_audio_missing_dismissed_srt-solo', 'i:1764000340000', 1764000340000),
  ('srt_book_detached_audio_paths_srt-solo', 'j:["C:\\Users\\fx\\Documents\\Fushi\\srt_books\\srt-solo\\old.mp3"]', 1764000340000),
  ('srt_book_audio_missing_dismissed_srt-gone', 'i:1764000340000', 1764000340000),
  -- H1：远端视频进度（含 #ep<n>）、看完标记、时长；与本地行 v-win-local 撞键的一组（LWW）
  ('video_remote_position_r-remote1', 'i:300000', 1764000350000),
  ('video_remote_position_at_r-remote1', 'i:1764000350000', 1764000350000),
  ('video_remote_position_r-remote2#ep3', 'i:42000', 1764000360000),
  ('video_remote_position_at_r-remote2#ep3', 'i:1764000360000', 1764000360000),
  ('video_remote_completed_r-remote1', 'i:1764000370000', 1764000370000),
  ('video_remote_completed_at_r-remote1', 'i:1764000370000', 1764000370000),
  ('video_remote_completed_r-remote2', 'i:0', 1764000380000),
  ('video_remote_completed_at_r-remote2', 'i:1764000380000', 1764000380000),
  ('video_duration_ms_r-remote1', 'i:1440000', 1764000350000),
  -- 与本地行同 uid：戳比行上的 last_played_at 新（键赢）
  ('video_remote_position_v-win-local', 'i:3700000', 1764000650000),
  ('video_remote_position_at_v-win-local', 'i:1764000650000', 1764000650000),
  -- 与本地行同 uid：戳与行上的 last_played_at 相等（平局保留本机行）
  ('video_remote_position_v-src-playlist', 'i:1000', 1764000700000),
  ('video_remote_position_at_v-src-playlist', 'i:1764000700000', 1764000700000),
  -- F5b：视频逐条播放偏好与其余状态键族（§10.1 第 3 条：本批一起搬表）。键名用 v182 写入方的
  -- 键构造器，值用写入方的真实编码：经 PreferencesRepository.setPref 写的带 PrefCodec 标签
  -- （i: / d: / s:），经 FushiDatabase.setPref 写的是裸串（覆盖并集、跨页配对缓存）。
  -- → video_playback_settings：调轴 / 音轨 / 副字幕源 / 副字幕调轴（各带 _at_ 戳）、音量、倍速、方向、弹幕剧集
  -- 主字幕调轴：setPref(videoRemoteDelayPrefKey, int)（video_fushi_page.dart 调轴写入）
  ('video_remote_delay_r-remote1', 'i:120', 1764000390000),
  ('video_remote_delay_at_r-remote1', 'i:1764000390000', 1764000390000),
  -- 音轨 / 副字幕源 / 副字幕调轴：_stampRemoteStringPref 一律写字符串（副字幕调轴是 int.toString()）
  ('video_remote_audio_track_r-remote1', 's:2', 1764000390000),
  ('video_remote_audio_track_at_r-remote1', 'i:1764000390000', 1764000390000),
  ('video_remote_secondary_subtitle_r-remote1', 's:embedded:3', 1764000390000),
  ('video_remote_secondary_subtitle_at_r-remote1', 'i:1764000390000', 1764000390000),
  ('video_remote_secondary_delay_r-remote1', 's:-80', 1764000390000),
  ('video_remote_secondary_delay_at_r-remote1', 'i:1764000390000', 1764000390000),
  -- 「清除回跟随主字幕」：值是空串、戳仍在（显式清除也要跨设备收敛）
  ('video_remote_secondary_delay_r-remote2', 's:', 1764000395000),
  ('video_remote_secondary_delay_at_r-remote2', 'i:1764000395000', 1764000395000),
  ('video_volume_v-win-local', 'd:0.65', 1764000390000),
  ('video_speed_v-win-local', 'd:1.5', 1764000390000),
  ('video_orientation::v-win-local', 's:portrait', 1764000390000),
  -- 弹幕剧集：setVideoDanmakuEpisodeId(bookUid, int)
  ('video_danmaku_episode/v-src-ep', 'i:1234', 1764000390000),
  -- → video_collection_playback_settings：系列音量 / 倍速（后缀 = media_collections.id）
  ('video_volume_collection_1', 'd:0.8', 1764000390000),
  ('video_speed_collection_1', 'd:1.25', 1764000390000),
  -- → media_play_coverage：IntervalCoverage.toJson() 的裸 JSON（FushiDatabase.setPref 不加标签）；
  -- 远端 host-playlist 的按集并集带 #ep<n> 后缀（BUG-2587）
  ('video_watch_coverage_v-win-local', '[[0,600000],[1200000,1800000]]', 1764000390000),
  ('video_watch_coverage_r-remote2#ep3', '[[0,42000]]', 1764000390000),
  ('music_lyric_coverage_t-live', '[[0,30000],[45000,90000]]', 1764000390000),
  -- → tts_resume_points：键后缀 = epub_books.book_key，值 = TtsResumePoint.toJson()（s/m/o/k）
  ('tts_resume_b-win-epub', 's:{"s":1,"m":120,"o":2500,"k":"tts-audio-key-1"}', 1764000390000),
  -- → airing_calendar_cache：唯一一个键，值 = encodeAiringScheduleCache()
  ('airing_calendar_cache', 's:{"fetchedAtMs":1764000000000,"signature":"1763856000|ids:21,9253","episodes":[{"mediaId":21,"episode":1100,"airingAt":1764003600,"romaji":"One Piece"},{"mediaId":9253,"episode":12,"airingAt":1764090000,"native":"シュタインズ・ゲート","cover":"https://img.example/9253.jpg"}]}', 1764000390000),
  -- → update_feed_checks：后缀 = UpdateFeedKind.dbValue
  ('updates_last_check_videoEpisode', 'i:1764000000000', 1764000390000),
  ('updates_last_check_appRelease', 'i:1764000100000', 1764000390000),
  -- → epub_spread_cache：EpubSpreadAnalyzer.saveCache 经 FushiDatabase.setPref 写裸 JSON {章序号: 与下一章成对}
  ('spread_match:b-win-epub', '{"0":true,"2":false}', 1764000390000),
  -- → galgame_capture_memories：键 = exe 路径 toLowerCase()（_captureMemoryKeyForGame），值 = GalCaptureMemory.toJson()
  ('gal_capture_memory::d:\games\vn\vn.exe', 's:{"excludedTracks":["fp-bgm"],"voiceTrack":"fp-voice","textThread":"fp-text","textThreadLen":24}', 1764000390000),
  -- → galgame_lookup_surfaces：键 = GalLookupSurfaceProfileV1.preferenceKeyForExePath，值 = 方案 toJson()
  ('gal_lookup_surface_v1::d:\games\vn\vn.exe', 's:{"schemaVersion":1,"exePath":"d:\\games\\vn\\vn.exe","exeSha256":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","mode":"auto","unsafeLeftClickAccepted":false,"variants":[]}', 1764000390000),
  -- E3：扫描索引快照 + 日志覆盖（书来源 2、漫画来源 6、有声书来源 5、游戏来源 4）
  ('media_source_scan_index_2', 's:{"v":1,"entries":{"Novel/a.epub":"u-b-src-epub","Novel/old.epub":"u-gone"},"rejected":{"Novel/notes.epub":"fp-notes"},"signatures":{"Novel/a.epub":"sig-a"}}', 1764000000000),
  -- 日志行：v182 的 BookSourceIndex.load 只 apply 行里出现的 u / r / s 字段，`{}` 什么都不改——
  -- old.epub 在 v182 下仍归 u-gone（删除只在整份 save 时生效，book_library_prune.dart），E3 回填以
  -- 这个结果为准；b.epub 一行被判为非书（r）
  ('media_source_scan_index_2~Novel/old.epub', 's:{}', 1764000010000),
  ('media_source_scan_index_2~Novel/b.epub', 's:{"r":"fp-b"}', 1764000010000),
  ('media_source_scan_index_6', 's:{"v":1,"entries":{"Vol1.cbz":"u-m-local"}}', 1764000000000),
  ('media_source_scan_index_5', 's:{"v":1,"entries":{"MangaDrama":"m-audio-manga"},"signatures":{"MangaDrama":"sig-md"}}', 1764000000000),
  ('media_source_scan_index_4', 's:{"v":1,"entries":{"VN":"g-1"}}', 1764000000000);

-- ── 偏好（Profile 快照：两个 Profile 的同名进度键与路径键）──────────────
INSERT INTO profile_settings (id, profile_id, category, key, value) VALUES
  (1, 1, 'pref', 'video_remote_position_r-remote1', 'i:290000'),
  (2, 1, 'pref', 'video_remote_position_at_r-remote1', 'i:1764000340000'),
  (3, 2, 'pref', 'video_remote_position_r-remote1', 'i:310000'),
  (4, 2, 'pref', 'video_remote_position_at_r-remote1', 'i:1764000400000'),
  (5, 2, 'pref', 'video_remote_position_r-remote2#ep3', 'i:1000'),
  (6, 2, 'pref', 'video_remote_position_at_r-remote2#ep3', 'i:1764000100000'),
  (7, 2, 'pref', 'video_remote_completed_r-remote2', 'i:1764000200000'),
  (8, 2, 'pref', 'video_remote_completed_at_r-remote2', 'i:1764000200000'),
  (9, 2, 'pref', 'video_volume_v-win-local', 'd:0.3'),
  (10, 1, 'pref', 'download_save_root', 's:D:\Downloads\Fushi'),
  (11, 2, 'pref', 'download_save_root', 's:C:\Users\fx\Documents\Fushi\anime_downloads\content'),
  (12, 2, 'pref', 'src:reader_fushi:font_catalog', '{"version":1,"fonts":[{"id":"f2","name":"Gothic","path":"C:\\Users\\fx\\Documents\\Fushi\\custom_fonts\\gothic.otf"}]}');
