part of '../backup_service.dart';

/// 一张表在备份导出里的去向。
enum BackupTableFate {
  /// 归属的类别**全部**未勾选时，导出副本整表清空（[_stripTablesOfExcludedCategories]）。
  followsCategories,

  /// 按行裁剪：由 [BackupTableRule.handler] 指名的专门逻辑决定哪些行随包，
  /// 其余照常出境（共享表、带每条内容选择的主表、偏好等）。
  rowLevel,

  /// 永不出境：导出时清空，覆盖导入时从本机 `pre-restore.bak` 回灌。
  deviceLocal,

  /// 私人使用痕迹：任何组合下导出时都清空。
  alwaysStripped,
}

/// [backupTableRules] 的一条规则。
@immutable
class BackupTableRule {
  const BackupTableRule.follows(this.categories)
    : fate = BackupTableFate.followsCategories,
      handler = null;

  const BackupTableRule.rowLevel(String this.handler)
    : fate = BackupTableFate.rowLevel,
      categories = const <BackupCategory>{};

  const BackupTableRule.deviceLocal()
    : fate = BackupTableFate.deviceLocal,
      categories = const <BackupCategory>{},
      handler = null;

  const BackupTableRule.alwaysStripped()
    : fate = BackupTableFate.alwaysStripped,
      categories = const <BackupCategory>{},
      handler = null;

  final BackupTableFate fate;

  /// [BackupTableFate.followsCategories] 的归属类别：任一被勾选，整表随包。
  final Set<BackupCategory> categories;

  /// [BackupTableFate.rowLevel] 的按行裁剪逻辑名（仅供阅读与审计）。
  final String? handler;

  /// 在勾选集合 [included] 下，导出副本是否必须整表清空。
  bool strippedFor(Set<BackupCategory> included) => switch (fate) {
    BackupTableFate.followsCategories => !categories.any(included.contains),
    BackupTableFate.alwaysStripped => true,
    BackupTableFate.rowLevel || BackupTableFate.deviceLocal => false,
  };
}

const Set<BackupCategory> _bookOrVideo = <BackupCategory>{
  BackupCategory.books,
  BackupCategory.videos,
};

/// 收藏句表名：分类表登记它，「保留本机内容」回灌面也列它（整表换回本机的），名字只写这一处。
const String _favoriteSentencesTable = 'favorite_sentences';
const String _favoriteWordsTable = 'favorite_words';

/// **每张表**在备份导出里的去向——唯一真相源。
///
/// 以前只有被某段剥离逻辑点名的表才受类别勾选约束，没人点名的表（剪贴板历史、
/// 最近打开流、视频刮削缓存与本地路径、AniDB 文件身份、书籍注音揭示状态……）
/// 不管勾了什么都整份随包出境——「只导出词典」的备份照样带着这些个人数据。
/// 守卫 `test/sync/backup_table_rules_guard_test.dart` 要求 schema 里每张表都在
/// 这里登记，新加表不归类就红。
///
/// 顺序即 [_stripTablesOfExcludedCategories] 的删除顺序：同组内子表在前。
const Map<String, BackupTableRule> backupTableRules = <String, BackupTableRule>{
  // ── 词典 ──
  'dictionary_metadata': BackupTableRule.rowLevel(
    '_stripDictionaryState / _stripGhostDictionaryRows',
  ),

  // ── 设置 / 配置档案 ──
  'preferences': BackupTableRule.rowLevel(
    'settingsPrefPredicate / _stripExcludedContentRegistry / _stripCredentials',
  ),
  'anki_mappings': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.settings,
  }),
  'profile_settings': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.profiles,
  }),
  'media_type_profiles': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.profiles,
  }),
  'book_profiles': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.profiles,
  }),
  'language_profiles': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.profiles,
  }),
  'profiles': BackupTableRule.rowLevel(
    '_stripExcludedDataCategories（勾了 srs 时保留 SRS 归属档案行）',
  ),

  // ── 书 ──
  'epub_books': BackupTableRule.rowLevel('_retainBooks'),
  'book_custom_css': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.books,
  }),
  'revealed_images': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.books,
  }),
  'manga_reader_overrides': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.books,
  }),
  'collection_book_aliases': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.books,
  }),
  'book_tombstones': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.books,
  }),
  // 独立字幕书无类别、恒随包；EPUB 有声书的配对行与它的 audiobooks 行同一身份，
  // 由 `_retainAudiobooks` 按身份一起删（BUG-5955 同类）。
  'srt_books': BackupTableRule.rowLevel('无类别：独立字幕书架条目恒随包'),

  // ── 有声书 ──
  'audio_cues': BackupTableRule.rowLevel('_retainAudiobooks'),
  'audiobooks': BackupTableRule.rowLevel('_retainAudiobooks'),

  // ── 视频（刮削元数据 / 本地路径 / 识别缓存）──
  'video_books': BackupTableRule.rowLevel('_retainVideos'),
  'video_sidecar_artifacts': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  'video_source_scrape_runs': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  'video_source_scrape_settings': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  'video_episode_binding_overrides': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  // v193：用户给目录指定的季号，同手动季集指定。
  'video_directory_seasons': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  // v167：用户 / AI 钉死的合集分栏（拍板台 iR6ccUys9H），同手动季集指定。
  'video_collection_section_overrides': BackupTableRule.follows(
    <BackupCategory>{BackupCategory.videos},
  ),
  'video_scrape_meta': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  'video_metadata_raw_snapshots': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  'video_metadata_provider_identities': BackupTableRule.follows(
    <BackupCategory>{BackupCategory.videos},
  ),
  'video_metadata_images': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  'video_metadata_credits': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  'video_metadata_work_terms': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  'video_metadata_extras': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  'video_metadata_episodes': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  'video_metadata_seasons': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  'video_metadata_works': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  'video_metadata_terms': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  'video_metadata_people': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  'video_metadata_characters': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  'anidb_file_identities': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  // v119 视频字幕 AI 校对的作品级专名表：含用户手编条目（用户数据），随「视频」
  // 类别出境。键是本机合集 / 作品 id，与 video_metadata_* 同样不进合并导入。
  'video_subtitle_glossaries': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),
  // v143 用户在字幕列表里手改的单条字幕文本（用户数据），随「视频」类别出境。
  // 键是本机视频 uid，与 video_subtitle_glossaries 一样不进合并导入。
  'video_subtitle_text_overrides': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
  }),

  // ── 游戏 ──
  'galgame_sources': BackupTableRule.rowLevel('_retainGames（FK cascade）'),
  'galgames': BackupTableRule.rowLevel('_retainGames'),
  // v134 的游戏台词表 galgame_text_lines 已在 v147 删除（「我库里的例句」下架后无读写者）。
  // 旧备份里带它也不用登记：恢复 / 合并导入先把备份库迁到当前版本，表在那一步就删掉了。

  // ── 书 / 视频共享 ──
  'media_tracking_outbox': BackupTableRule.follows(_bookOrVideo),
  'media_tracking_mappings': BackupTableRule.follows(_bookOrVideo),
  'media_tracking_suggestions': BackupTableRule.follows(_bookOrVideo),
  // v151: the do-not-track list and the remembered media server episodes go
  // with the links they belong to.
  'media_tracking_ignored': BackupTableRule.follows(_bookOrVideo),
  'media_tracking_remote_episodes': BackupTableRule.follows(_bookOrVideo),
  'series': BackupTableRule.follows(_bookOrVideo),
  'collection_member_tombstones': BackupTableRule.follows(_bookOrVideo),
  // v129 作品图谱：连接跨书 / 视频 / 游戏三类内容，任一勾选就随包（端点本机不在
  // 的连接照常保留，详情页显示「未入库」灰卡），三类全不勾整表清空。
  'media_links': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.books,
    BackupCategory.videos,
    BackupCategory.games,
  }),
  // v135 作品图谱 L5：人物身份桥（Wikidata 桥接缓存 + 用户确认 / 否决的「同一人」）
  // 连接视频 / 游戏 / 音乐三域的人物，任一勾选就随包；只含外部 id 与人物引用串。
  'person_identity_bridges': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.videos,
    BackupCategory.games,
    BackupCategory.music,
  }),
  // v135：动画集 ↔ 原作卷 / 章的手动对应点（用户数据，端点是书与视频）。
  'adaptation_progress_anchors': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.books,
    BackupCategory.videos,
  }),

  // ── 合集 / 书架 / 标签 / 同步墓碑（按 media_type 行级裁剪）──
  'collection_scrape_meta': BackupTableRule.rowLevel(
    '随 media_collections FK cascade',
  ),
  // v162：起点也可以是单视频（散装电影），随 video_books 一起裁剪。
  'collection_relations': BackupTableRule.rowLevel(
    '随 media_collections / video_books FK cascade',
  ),
  'media_images': BackupTableRule.rowLevel(
    '随 media_collections / video_books FK cascade',
  ),
  // v155：单本书 / 字幕书 / 游戏的刮削资料与附加图——与 collection_scrape_meta /
  // media_images 同族的可重建缓存，宿主是逻辑外键（同 media_privacy_flags），
  // 被裁剪内容的行按宿主收敛。
  'item_scrape_meta': BackupTableRule.rowLevel('_stripOrphanUserDataTables'),
  'item_images': BackupTableRule.rowLevel('_stripOrphanUserDataTables'),
  'media_collection_items': BackupTableRule.rowLevel(
    '_stripOrphanUserDataTables',
  ),
  'media_collections': BackupTableRule.rowLevel('_stripOrphanUserDataTables'),
  'shelf_entries': BackupTableRule.rowLevel('_stripOrphanUserDataTables'),
  'tag_assignments': BackupTableRule.rowLevel('_stripOrphanUserDataTables'),
  // v122 作品级私密标记：与 tag_assignments 同一套宿主逻辑外键，被裁剪内容的标记
  // 一并收敛掉。
  'media_privacy_flags': BackupTableRule.rowLevel('_stripOrphanUserDataTables'),
  // v156 作品级 NSFW 标记：同上。
  'media_nsfw_flags': BackupTableRule.rowLevel('_stripOrphanUserDataTables'),
  // v171 上锁标记：同 media_privacy_flags / media_nsfw_flags（宿主逻辑外键）。
  'media_locked_flags': BackupTableRule.rowLevel('_stripOrphanUserDataTables'),
  // v171 解锁口令摘要：跟着上锁标记走——导出副本里一条上锁记录都不剩就不带它。
  'media_lock_credentials': BackupTableRule.rowLevel(
    '_stripOrphanUserDataTables',
  ),
  'book_tags': BackupTableRule.rowLevel('_stripOrphanUserDataTables'),
  'book_tag_membership_tombstones': BackupTableRule.rowLevel(
    '_stripOrphanUserDataTables',
  ),
  'sync_deletion_tombstones': BackupTableRule.rowLevel(
    '_stripOrphanUserDataTables',
  ),
  'media_sources': BackupTableRule.rowLevel('_stripOrphanUserDataTables'),
  // v145：用户单独删掉的自动音乐来源（不再登记回来）。挂在 owner 视频来源上（FK
  // cascade）：不含视频的导出裁掉视频来源时随之清空，见 backup_service 的
  // media_sources 裁剪。
  'music_auto_source_dismissals': BackupTableRule.rowLevel(
    '随 media_sources FK cascade',
  ),

  // ── 进度 ──
  'reader_positions': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.progress,
  }),
  // v183（设计 §3.9）：漫画的进度只在章状态上（本地卷是单章作品），它就是进度，不再
  // 随书走。
  'manga_chapter_states': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.progress,
  }),
  'bookmarks': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.progress,
  }),
  // v128 内置浏览器历史 / 书签（含文件夹）：浏览「进度」，随进度类别走。
  'web_browser_history': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.progress,
  }),
  'web_browser_bookmarks': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.progress,
  }),
  // 「最近打开流」：带进度两数，外部媒体行还带 URL 与标题快照。
  'media_open_history': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.progress,
  }),

  // ── 统计（与 _statisticsTables 一致，守卫钉死）──
  'reading_statistics': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.statistics,
  }),
  'reading_hourly_logs': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.statistics,
  }),
  'video_watch_statistics': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.statistics,
  }),
  'video_hourly_logs': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.statistics,
  }),
  'mining_statistics': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.statistics,
  }),
  'lookup_mining_counters': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.statistics,
  }),
  'mined_sentences': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.statistics,
  }),
  // v191：制卡释义（拆自 mined_sentences.glossary）与去重后的样式。历史行裁掉时级联删掉，
  // 引用删光的样式由触发器回收；不单独计数，「统计」的行数口径不变。
  'mined_glossaries': BackupTableRule.rowLevel('随 mined_sentences FK cascade'),
  'mined_glossary_style_refs': BackupTableRule.rowLevel(
    '随 mined_glossaries FK cascade',
  ),
  'mined_glossary_styles': BackupTableRule.rowLevel(
    '随 mined_glossary_style_refs 的回收触发器',
  ),
  // 收藏词与收藏句同属用户收藏内容（BUG-2421），归「书籍」类别而非「统计」。
  _favoriteWordsTable: BackupTableRule.follows(<BackupCategory>{
    BackupCategory.books,
  }),
  // v166：收藏句（原偏好 `favorite_sentences`，BUG-816 起归「书籍」类别）。
  _favoriteSentencesTable: BackupTableRule.follows(<BackupCategory>{
    BackupCategory.books,
  }),
  'activity_events': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.statistics,
  }),
  'galgame_sessions': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.statistics,
  }),
  'study_segments': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.statistics,
  }),
  'study_segment_tombstones': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.statistics,
  }),
  'statistics_tombstones': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.statistics,
  }),

  // 复习（SRS）的表不在主库里：归 Rust 的 srs.db，随「复习」类别整份快照进 zip 的 `srs.db`
  // 条目（docs/specs/2026-10-23-srs-rust-store.md §4，见 backup_srs_tables.dart）。

  // ── 音乐用户数据（v130；与 musicUserTables 一致，子表在前）──
  'music_playlist_entries': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.music,
  }),
  'music_playlists': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.music,
  }),
  // 远程曲目（v148）：歌单条目可能引用它，与歌单同进同出；身份与设备无关（来源 + 条目 id
  // 派生），不含本机路径。
  'music_remote_tracks': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.music,
  }),
  'music_lyrics': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.music,
  }),
  'music_videos': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.music,
  }),
  'music_play_events': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.music,
  }),
  // 逐曲断点续播（v145）：与播放流同一类别、同一身份（trackUid）。
  'music_resume_points': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.music,
  }),

  // ── 私人使用痕迹 ──
  'search_history_items': BackupTableRule.alwaysStripped(),
  'dictionary_history': BackupTableRule.alwaysStripped(),
  // v151: this device's log of sends to tracking sites (capped, 500 rows).
  'media_tracking_activity': BackupTableRule.alwaysStripped(),

  // ── 设备本地（= _deviceLocalTables）──
  'clipboard_history': BackupTableRule.deviceLocal(),
  'video_download_subscription_items': BackupTableRule.deviceLocal(),
  'video_download_job_subtitles': BackupTableRule.deviceLocal(),
  'video_download_job_files': BackupTableRule.deviceLocal(),
  'video_download_subscriptions': BackupTableRule.deviceLocal(),
  'video_download_jobs': BackupTableRule.deviceLocal(),
  'manga_source_preferences': BackupTableRule.deviceLocal(),
  'manga_online_sources': BackupTableRule.deviceLocal(),
  'manga_extensions': BackupTableRule.deviceLocal(),
  'manga_extension_stores': BackupTableRule.deviceLocal(),
  'manga_trusted_signers': BackupTableRule.deviceLocal(),
  'sync_baselines': BackupTableRule.deviceLocal(),
  'fushi_paired_peers': BackupTableRule.deviceLocal(),
  'web_mine_queue': BackupTableRule.deviceLocal(),
  'video_file_specs': BackupTableRule.deviceLocal(),
  'update_feed_entries': BackupTableRule.deviceLocal(),
  'manga_download_jobs': BackupTableRule.deviceLocal(),
  'pending_mine_queue': BackupTableRule.deviceLocal(),
  // v124：AI 整理记录（本机做过哪些整理、供撤销），设备本地。
  'library_organize_runs': BackupTableRule.deviceLocal(),
  'library_organize_changes': BackupTableRule.deviceLocal(),
  // v136：AI 助手对话与操作记录，设备本地，见 2026-10-26 设计稿 §5.3。
  'ai_agent_sessions': BackupTableRule.deviceLocal(),
  'ai_agent_actions': BackupTableRule.deviceLocal(),
  // v128：内置浏览器标签页会话 / 最近关闭 / 下载记录，设备本地。
  'web_browser_session_tabs': BackupTableRule.deviceLocal(),
  // v175：服务器曲目的离线副本（本机文件路径）。
  'music_server_downloads': BackupTableRule.deviceLocal(),
  // v176：服务器曲目的离线补发队列与客户端状态（设备本地）。
  'music_server_pending_actions': BackupTableRule.deviceLocal(),
  'music_server_track_states': BackupTableRule.deviceLocal(),
  'web_browser_closed_tabs': BackupTableRule.deviceLocal(),
  'web_browser_downloads': BackupTableRule.deviceLocal(),
  // v130 音乐曲库目录：设备本地（本机重扫产物 + 绝对路径，见 _deviceLocalTables）。
  'music_track_credits': BackupTableRule.deviceLocal(),
  'music_tracks': BackupTableRule.deviceLocal(),
  'music_albums': BackupTableRule.deviceLocal(),
  'music_artists': BackupTableRule.deviceLocal(),
  'music_disc_sources': BackupTableRule.deviceLocal(),
  // v131：OP / ED 声纹比对的按集缓存，设备本地（见 _deviceLocalTables）。
  'video_theme_song_spans': BackupTableRule.deviceLocal(),
  // v163：作品图谱 AI 裁决缓存，设备本地（见 _deviceLocalTables）。
  'media_link_ai_verdicts': BackupTableRule.deviceLocal(),
  // v165：视频内容指纹缓存，设备本地（见 _deviceLocalTables）。
  'video_content_fingerprints': BackupTableRule.deviceLocal(),
  // v172：本地 MV 自动匹配缓存，设备本地（见 _deviceLocalTables）。
  'music_video_prints': BackupTableRule.deviceLocal(),
  'music_video_match_files': BackupTableRule.deviceLocal(),
  'music_video_match_checks': BackupTableRule.deviceLocal(),
  // v185：自动导入歌单的列表文件指纹，设备本地（见 _deviceLocalTables）。
  'music_playlist_file_imports': BackupTableRule.deviceLocal(),
  // v135：游戏 VNDB 配音表缓存，设备本地（见 _deviceLocalTables）。
  'game_voice_casts': BackupTableRule.deviceLocal(),
  // v133：音乐刮削三表（识别结论 / 原始快照 / 字段锁），键含本机路径派生的 track_uid、
  // 可由重刮重建，设备本地（见 _deviceLocalTables）。
  'music_scrape_meta': BackupTableRule.deviceLocal(),
  'music_metadata_raw_snapshots': BackupTableRule.deviceLocal(),
  'music_locked_fields': BackupTableRule.deviceLocal(),
  // v145：曲目 uid 别名，设备本地（见 _deviceLocalTables）。
  'music_track_uid_aliases': BackupTableRule.deviceLocal(),
  'remote_audio_bindings': BackupTableRule.deviceLocal(),
  'media_server_book_links': BackupTableRule.deviceLocal(),
  // v187：互联 host 的 progress-only 记录，设备本地（见 _deviceLocalTables）。
  'progress_only_books': BackupTableRule.deviceLocal(),
  'progress_only_positions': BackupTableRule.deviceLocal(),
  // v187 段 10：在线源漫画章状态的 progress-only 记录，设备本地（同上）。
  'progress_only_manga_series': BackupTableRule.deviceLocal(),
  'progress_only_manga_chapters': BackupTableRule.deviceLocal(),
  // v153：服务器托管词典的本机目录行，键是本机配对的 hostId（见 _deviceLocalTables）。
  'remote_dictionary_metadata': BackupTableRule.deviceLocal(),

  // ── 第 3 批（v183，fushi_core batch3_tables.dart）──
  // 段账本：这台设备的迁移 / 宿主文件步骤历史（见 _deviceLocalTables）。
  'schema_migration_segments': BackupTableRule.deviceLocal(),
  // D3 受管文件账本（设计 §3.2）：设备本地、不随包，也**不从本机 bak 回灌**——恢复出来
  // 的库里路径列才是事实来源，由首轮对账按 StoredPath 重建。子表在前。
  'managed_file_intake': BackupTableRule.alwaysStripped(),
  'managed_file_refs': BackupTableRule.alwaysStripped(),
  'managed_files': BackupTableRule.alwaysStripped(),
  // E3 来源成员表（§3.3）：外键指着随包恢复的 media_sources，回灌本机旧行会对不上
  // 来源 id；恢复后由下一轮扫描重建。
  'source_entries': BackupTableRule.alwaysStripped(),
  // E5 增强作业（§3.4）：单元身份属于本机书库，恢复后由扫描重新入列。
  'library_enrichment_jobs': BackupTableRule.alwaysStripped(),
  // H1 视频进度（§3.6）、I2 有声书位置（§3.8）、F5b TTS 朗读断点：备份「进度」类别。
  // video_progress 另随 video_books 行级裁剪：_retainVideos 剪掉的视频连带剪它的进度行
  // （本地视频的进度行键就是 book_uid）。视图 video_book_entries 对它左连接，整表清空
  // 只让视频按「没看过」投影，视频行照常可见。
  // tts_resume_ 旧键族归「设置」类别只是没登记时的默认策略；它是续读位置，与有声书
  // 位置同类（集成方代拍，见 #4752 正文「F5b 备份去向」、拍板台
  // design-b3-f5b-backup-sync）。
  'video_progress': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.progress,
  }),
  'audiobook_progress': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.progress,
  }),
  'tts_resume_points': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.progress,
  }),
  // I1 有声书身份（§3.7）：与 srt_books 一样恒随包。无主身份行不靠裁剪代码：
  // audiobooks / srt_books 的删除触发器在最后一个引用行删掉时同步删身份行，
  // _retainAudiobooks 剪掉的书连身份一起消失。
  'audiobook_identities': BackupTableRule.rowLevel(
    '无类别：随 audiobooks / srt_books（删除触发器剪无主行）',
  ),
  // I2 有声书逐本播放设置、F5b 视频逐条 / 逐系列播放设置：备份「设置」类别（旧偏好键
  // 一直随设置类别走）。逐系列设置的键是合集的本机自增 id，「保留本机设置」回灌时按合集
  // 语义身份改指（restore.part `_snapshotRebinders`）。
  'audiobook_playback_settings': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.settings,
  }),
  'video_playback_settings': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.settings,
  }),
  'video_collection_playback_settings': BackupTableRule.follows(
    <BackupCategory>{BackupCategory.settings},
  ),
  // F5b 学习时长覆盖窗口：统计页的观看 / 听歌时长来源，跟「统计」类别——它是
  // video_watch_statistics 等计数的去重依据，两者必须同进同出，否则只恢复其中一边会
  // 重复计时或漏计（旧键族归「设置」类别是没登记时的默认策略）。
  'media_play_coverage': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.statistics,
  }),
  // F5b 纯缓存（放送日历、EPUB 跨页配对）：可重算，不随包、不回灌。
  'airing_calendar_cache': BackupTableRule.alwaysStripped(),
  'epub_spread_cache': BackupTableRule.alwaysStripped(),
  // F5b 更新流检查时刻：与它判定的 update_feed_entries 同为设备本地。旧键族随备份恢复
  // 检查时刻却不恢复条目，换机恢复后到期判据以为刚查过、更新流空到下个周期——两者必须
  // 同去向。
  'update_feed_checks': BackupTableRule.deviceLocal(),
  // F5b 游戏捕获记忆 / 查词浮层方案：键是本机 exe 路径（不跨设备同步），但旧键族一直随
  // 备份「设置」类别走（profileUnsynced）——同一台机器重装后恢复备份要能找回，不改。
  'galgame_capture_memories': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.settings,
  }),
  'galgame_lookup_surfaces': BackupTableRule.follows(<BackupCategory>{
    BackupCategory.settings,
  }),
  // M2b LNReader（§3.10）：与 <support>/lnreader/ 目录的去向一致（不进备份，覆盖恢复后
  // 从本机 bak 回灌）。子表在前。
  'lnreader_plugin_storage': BackupTableRule.deviceLocal(),
  'lnreader_plugins': BackupTableRule.deviceLocal(),
  'lnreader_stores': BackupTableRule.deviceLocal(),
};

/// 各类别「随它走的表」（[backupTableRules] 里 follows 到它的表集合）最近一次变动所在的
/// schema 版本；没登记的类别自有备份格式起没变过。
///
/// 备份清单里的行数（[BackupMeta.progressCount] 等）是导出方按**它那一版**的规则数的，
/// 导入时决定给不给某类别的开关、不勾时剥哪些表，用的却是本版规则。清单 schema 早于这里
/// 登记的版本时那一项行数口径对不上（[BackupMeta.currentRuleRowCount] 返回 null），导入改为
/// 窥探包内库、按本版口径现数。否则旧包里那张换了类别的表会被数漏：类别不出开关 → 覆盖
/// 导入当成未勾 → 整表剥掉。
///
/// **生效范围**：只有 [BackupMeta.rowCountedCategories] 里的类别（清单记了行数、导入按行数
/// 决定开关）参与这道版本门控（[BackupMeta.currentRuleRowCount] 只查它们）。「书」「设置」
/// 等其余类别不按清单行数出开关，这里的登记只是给守卫留的表集合变动记录，不改变导入行为。
///
/// 改某类别的表集合时必须把它登记成那一版的 schema（守卫
/// `test/sync/backup_category_rules_epoch_guard_test.dart` 钉住各类别的表集合，变了就红）。
const Map<BackupCategory, int> backupCategoryRulesSince = <BackupCategory, int>{
  // v183（设计 §3.9）：manga_chapter_states 从「书」改随「进度」；
  // v193（BUG-2421）：favorite_words 从「统计」迁至「书」（与 favorite_sentences 同档）。
  BackupCategory.books: 193,
  // v183：+ manga_chapter_states（L1）、audiobook_progress / video_progress /
  // tts_resume_points（偏好键族搬表）。
  BackupCategory.progress: 183,
  // v183（F5b）：偏好键族搬成的播放设置表、galgame 捕获记忆 / 查词面。
  BackupCategory.settings: 183,
  // v183（F5b）：media_play_coverage（取代 *_coverage_ 偏好键族）；
  // v193（BUG-2421）：移出 favorite_words。
  BackupCategory.statistics: 193,
  // v193: video_directory_seasons
  BackupCategory.videos: 193,
};

/// 跟着 [category] 走的表（[backupTableRules] 里 `follows` 且含该类别），按规则表顺序
/// （同组子表在前）。类别的剥离面、计数面与「保留本机」回灌面都从这里派生，不再各自
/// 手写表名：新表登记进规则表就自动跟上（以前进度类别的计数只数 `reader_positions` +
/// `bookmarks`，剥离却另有一份名单，两边一漂移就静默丢数据）。
List<String> backupTablesFollowing(BackupCategory category) => <String>[
  for (final MapEntry<String, BackupTableRule> e in backupTableRules.entries)
    if (e.value.fate == BackupTableFate.followsCategories &&
        e.value.categories.contains(category))
      e.key,
];

/// 覆盖导入时从本机恢复前快照整表回灌的表面（都走
/// `BackupRestoreService._reapplyTableFromSnapshot`）：设备本地表、「保留本机设置」时回灌
/// 的设置类别表与配置档案层、词典层、收藏句。这些表若有整数外键指向随包恢复的表（自增
/// id 已换成备份包里的），原样拷回就撞外键或挂错行，必须登记改指法
/// （[backupSnapshotRebinderTablesForTesting]）。守卫 `backup_table_rules_guard_test.dart`
/// 用 `PRAGMA foreign_key_list` 核对两边一致。
@visibleForTesting
Set<String> get backupLocalReapplySurfaceForTesting => <String>{
  ..._deviceLocalTables,
  ...backupTablesFollowing(BackupCategory.settings),
  ...BackupRestoreService._settingsLayerTables,
  ...BackupRestoreService._dictionaryLayerTables,
  _favoriteSentencesTable,
  _favoriteWordsTable,
};

/// 回灌时按语义身份改指外键的表（`BackupRestoreService._snapshotRebinders`）。
@visibleForTesting
Set<String> get backupSnapshotRebinderTablesForTesting =>
    BackupRestoreService._snapshotRebinders.keys.toSet();

/// 守卫测试用：各段专门剥离逻辑点名的表清单，用来核对与 [backupTableRules]
/// 不漂移。
@visibleForTesting
Map<String, List<String>> get backupNamedTableListsForTesting =>
    <String, List<String>>{
      'deviceLocal': _deviceLocalTables,
      'deviceLocalParentFirst': _deviceLocalTablesParentFirst,
      'statistics': _statisticsTables,
    };

/// 按 [backupTableRules] 清空导出副本里**必须不随包**的表：归属类别全部未勾选
/// 的 [BackupTableFate.followsCategories] 表，以及 [BackupTableFate.alwaysStripped]
/// 表。跑在各段专门剥离之后，作为统一的兜底：专门逻辑已清过的表在这里是空操作。
/// 外键保持开启、按 [backupTableRules] 的子表在前顺序删，cascade / setNull 照常生效。
/// 最后 VACUUM + checkpoint，删掉的原文不留在空闲页 / WAL。
///
/// 表名逐个取自 [backupTableRules]，其中有同步内核的表，所以带内核写标注。
Future<void> _stripTablesOfExcludedCategories(
  String dbDirectory,
  Set<BackupCategory> included,
) async {
  final FushiDatabase db = FushiDatabase.open(
    dbDirectory,
    access: _backupAccess,
    hostContext: AppDatabaseHostContexts.live,
  );
  try {
    await db.transaction(() async {
      for (final MapEntry<String, BackupTableRule> e
          in backupTableRules.entries) {
        if (!e.value.strippedFor(included)) continue;
        await db.customStatement('DELETE FROM ${e.key}');
      }
    });
    await db.customStatement('VACUUM');
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
  } finally {
    await db.close();
  }
}
