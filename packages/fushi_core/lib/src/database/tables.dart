import 'package:drift/drift.dart';

import '../prefs/raw_pref_access.dart';
import '../storage/stored_path.dart';
import '../storage/stored_path_values.dart';
import 'galgame_cover_origin.dart';
import 'video_download_subtitle_pin.dart';

// ── media_open_history（v80：取代 jidoujisho 血统的 media_items） ────
/// 「最近打开流」：一行 = 一个媒体条目最近一次被打开的事实。旧 media_items 把
/// 身份（uniqueKey/mediaIdentifier 双轨）、展示快照（title/author/**base64 图片
/// 进 SQLite 行**）、播放状态（position/duration）、UI 能力位（canDelete/canEdit）
/// 四种东西摊成 19 列；本表只留身份 + 时刻 + 排序/换算要用的两个进度数，其余
/// 全部收进 [snapshotJson]（重开外部媒体的必要载荷——在线漫画/网页/流媒体没有
/// 库表行可 join，title/封面/源参数只能随历史行走；库内媒体的快照只是打开当时
/// 的展示缓存，真相仍在专表）。
///
/// 主键 (mediaSource, mediaId) 与旧 uniqueKey（'$source/$id'）同构，去掉自增
/// id 与派生列。UI 能力位回归运行时按 source 推导，不再持久化。新写入不再产生
/// base64 图片（无活写入方）；v80 前遗留的 base64 随 snapshot 平移，随行被
/// trim 自然消亡。
@DataClassName('MediaOpenHistoryRow')
class MediaOpenHistory extends Table {
  /// 媒体类型 key（冻结值域 = 旧 mediaTypeIdentifier：'reader' / 'player' / …）。
  TextColumn get mediaType => text()();

  /// 媒体源 key（旧 mediaSourceIdentifier）。
  TextColumn get mediaSource => text()();

  /// 源内身份（旧 mediaIdentifier：库内 = bookKey 派生 URI，外部 = URL）。
  TextColumn get mediaId => text()();

  /// 最后打开毫秒戳（排序与 trim 的键；旧 imported_at 平移）。
  IntColumn get openedAt => integer().withDefault(const Constant(0))();

  /// 进度两数（互联 host 的百分比换算要在 SQL 面上可用，故留列不进 JSON）。
  IntColumn get position => integer().withDefault(const Constant(0))();
  IntColumn get duration => integer().withDefault(const Constant(0))();

  /// 其余展示/重开载荷（MediaItem.toJson 去掉列化字段后的 JSON）。Dart 侧是
  /// [MediaOpenSnapshot]：封面 `imageUrl` 是 [StoredPath]（本地封面的逻辑路径或远端地址）。
  TextColumn get snapshotJson => text()
      .withDefault(const Constant('{}'))
      .map(const MediaOpenSnapshotConverter())();

  @override
  Set<Column> get primaryKey => {mediaSource, mediaId};
}

// ── anki_mappings ──────────────────────────────────────────────────
@DataClassName('AnkiMappingRow')
class AnkiMappings extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get label => text().unique()();
  TextColumn get model => text()();
  TextColumn get exportFieldKeysJson => text()();
  TextColumn get creatorFieldKeysJson => text()();
  TextColumn get creatorCollapsedFieldKeysJson => text()();
  IntColumn get order => integer()();
  TextColumn get tagsJson => text()();
  TextColumn get enhancementsJson => text()();
  TextColumn get actionsJson => text()();
  BoolColumn get exportMediaTags =>
      boolean().withDefault(const Constant(true))();
  BoolColumn get useBrTags => boolean().withDefault(const Constant(true))();
  BoolColumn get prependDictionaryNames =>
      boolean().withDefault(const Constant(true))();
}

// ── search_history_items ────────────────────────────────────────────
@DataClassName('SearchHistoryItemRow')
@TableIndex(name: 'idx_search_history_key', columns: {#historyKey})
class SearchHistoryItems extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get historyKey => text()();
  TextColumn get searchTerm => text()();
  TextColumn get uniqueKey => text().unique()();
}

// ── audiobooks ──────────────────────────────────────────────────────
/// v183（I2）删了 `follow_audio` 列：正文跟随是逐本播放设置，唯一真相在
/// `audiobook_playback_settings.follow_audio`。旧列 v182 从不读（只认偏好），
/// `i2/state` 不回填、直接删。
@DataClassName('AudiobookRow')
@TableIndex.sql(
  'CREATE UNIQUE INDEX idx_audiobooks_audiobook_id ON audiobooks (audiobook_id) '
  "WHERE audiobook_id != ''",
)
@TableIndex(name: 'idx_audiobooks_book_key', columns: {#bookKey})
class Audiobooks extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get bookKey => text().unique()();
  TextColumn get audioRoot =>
      text().nullable().map(const StoredPathConverter())();
  TextColumn get audioPathsJson =>
      text().nullable().map(const StoredPathListConverter())();
  TextColumn get alignmentFormat => text()();
  TextColumn get alignmentPath =>
      text().map(const OptionalStoredPathConverter())();
  TextColumn get healthKindRaw => text().nullable()();
  IntColumn get matchRatePct => integer().nullable()();
  DateTimeColumn get healthMeasuredAt => dateTime().nullable()();
  TextColumn get healthReason => text().nullable()();

  /// v183（I1）：有声书单一身份 `audiobook_identities.audiobook_id`；`''` = 尚未绑定。
  /// 部分唯一索引 `idx_audiobooks_audiobook_id`（`WHERE audiobook_id != ''`）。
  TextColumn get audiobookId => text().withDefault(const Constant(''))();
}

// ── audio_cues ──────────────────────────────────────────────────────
@DataClassName('AudioCueRow')
@TableIndex(
  name: 'idx_audio_cues_book_chapter_sentence',
  columns: {#bookKey, #chapterHref, #sentenceIndex},
)
class AudioCues extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get bookKey => text()();
  TextColumn get chapterHref => text()();
  IntColumn get sentenceIndex => integer()();
  TextColumn get textFragmentId => text()();
  TextColumn get cueText => text()();
  IntColumn get startMs => integer()();
  IntColumn get endMs => integer()();
  IntColumn get audioFileIndex => integer()();

  /// v160：转录产物的逐 token 发射时间（`{"t":[token...],"o":[相对 startMs 的毫秒...]}`），
  /// 与本行 cue **重切 / 后处理之后**的边界同步；非转录字幕 / 存量行为 NULL。
  /// 编解码只在 `AudioCue.fromRow` / `toCompanion`（fushi_audio）。
  TextColumn get tokenTimingJson => text().nullable()();
}

// ── srt_books ───────────────────────────────────────────────────────
@DataClassName('SrtBookRow')
@TableIndex(name: 'idx_srt_books_audiobook_id', columns: <Symbol>{#audiobookId})
@TableIndex(name: 'idx_srt_books_book_key', columns: {#bookKey})
class SrtBooks extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get uid => text().unique()();
  TextColumn get title => text()();
  TextColumn get author => text().nullable()();
  TextColumn get audioRoot =>
      text().nullable().map(const StoredPathConverter())();
  TextColumn get audioPathsJson =>
      text().nullable().map(const StoredPathListConverter())();
  TextColumn get srtPath => text().map(const OptionalStoredPathConverter())();
  TextColumn get coverPath =>
      text().nullable().map(const StoredPathConverter())();

  /// 原始入库时刻（毫秒，跨设备保留、展示与排序用；同步资产包导入时沿用包内值）。
  IntColumn get importedAt => integer()();

  /// v118：本机开始拥有这条字幕书的时刻（毫秒，设备本地，同 [EpubBooks.localAddedAt]
  /// 的语义与理由）。写入单点 [FushiDatabase.upsertSrtBook]：插入时未携带 → now；
  /// 冲突转更新时永不改写。v118 迁移以 importedAt 回填存量行。
  IntColumn get localAddedAt => integer().nullable()();
  // Standalone SRT books (no backing epub) use the empty-string sentinel.
  TextColumn get bookKey => text().withDefault(const Constant(''))();

  /// v88：字幕书/有声书的内容语言（BCP-47）。SRT 文件本身不声明语言，所以这一列
  /// 只能由用户指定；null = 未知，正文不写 font-family（不猜）。
  TextColumn get language => text().nullable()();

  /// v183（I1）：有声书单一身份 `audiobook_identities.audiobook_id`；`''` = 尚未绑定。
  TextColumn get audiobookId => text().withDefault(const Constant(''))();

  /// v183（I1，吸收 `srt_book_audio_missing_dismissed_` 键族）：用户关掉「音频缺失」
  /// 提示时的那组音频路径（`StoredPath` 文本形态的 JSON 数组）；NULL = 没关过。提示只对
  /// **这一组**路径关闭，路径换了重新提示（`SrtBookMissingAudio.isDismissed` 的语义），
  /// 所以存路径集而不是时刻（设计稿 §3.7 写的 `audio_missing_dismissed_at` 表达不了它）。
  TextColumn get audioMissingDismissedPathsJson =>
      text().nullable().map(const StoredPathListConverter())();

  /// v183（I1，吸收 `srt_book_detached_audio_paths_` 键族）：已解绑的音频路径列表
  /// （`StoredPath` 文本形态的 JSON 数组）。
  TextColumn get detachedAudioPathsJson =>
      text().nullable().map(const StoredPathListConverter())();

  /// v187 段 7（拍板台 pr4882b）：这组 cue 没能分到各音频文件时，探不出时长的那几个
  /// 文件名（basename 的 JSON 数组，非空）；NULL = 这组 cue 已按文件分好或不需要分。
  /// 单时间轴字幕 + 多个音频文件、有文件读不出时长时 cue 全留在第 0 个文件（BUG-5957），
  /// 第 2 个文件起的句子播放 / 跳转都对不上；记在行上让书架角标一直看得到，与 EPUB 有声书
  /// 的健康度（`audiobooks.health_*`）同一诉求。
  ///
  /// 这是**这组 cue** 的属性：唯一写口是 `SrtBookRepository.saveCues`（整组替换 cue 时
  /// 一并重写，换了 cue 不会留下旧结论），同步包随 cue 一起带（`cuesNotSplitFiles`）。
  /// 只对独立字幕书有意义；EPUB / 漫画有声书的配对行恒为 NULL（健康度在 `audiobooks`）。
  TextColumn get cuesNotSplitFilesJson => text().nullable()();
}

// ── reader_positions ────────────────────────────────────────────────
@DataClassName('ReaderPositionRow')
class ReaderPositions extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// v82 起的书稳定身份:epub 书 = EpubBooks.uid(本机稳定,标题改名不丢位置);
  /// 非 epub 域(SRT 书等)沿用其既有稳定键。刻意无 FK——本表跨书族,孤儿防线
  /// 在应用层(host service 写入闸门 + deleteEpubBook 显式清理)。
  TextColumn get bookUid => text().unique()();
  IntColumn get sectionIndex => integer()();
  IntColumn get normCharOffset => integer()();
  // BUG-162: section 内精确绝对字符偏移（退出再进的恢复锚）。-1 = 无精确偏移
  // （恢复回退 normCharOffset 分数）。取代了原 ttuCharOffset（sync 精确缓存列，
  // 已随云同步精度退化为 normCharOffset 分数而删除，合并为单一阅读位置精确列）。
  IntColumn get charOffset => integer().withDefault(const Constant(-1))();
  IntColumn get updatedAt => integer()();
}

// ── bookmarks ─────────────────────────────────────────────────────
@DataClassName('BookmarkRow')
@TableIndex.sql(
  'CREATE INDEX idx_bookmarks_book_uid_created ON bookmarks (book_uid, created_at DESC)',
)
class Bookmarks extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// v82:= EpubBooks.uid。无 SQL FK(uid 唯一性是 partial 索引,FK 会
  /// mismatch);删书清理走 deleteEpubBook 显式级联,守卫测试兜底。
  TextColumn get bookUid => text()();
  IntColumn get sectionIndex => integer()();
  IntColumn get normCharOffset => integer()();
  TextColumn get label => text()();
  IntColumn get createdAt => integer()();
  TextColumn get bookTitle => text().nullable()();
  IntColumn get pageInChapter => integer().nullable()();
  IntColumn get totalPagesInChapter => integer().nullable()();

  /// v127：书签所在页首字符的章内精确字符偏移（与 [ReaderPositions.charOffset]
  /// 同计量）。存字符而不是页码：改字号 / 边距后页码会变，字符位置不变。-1 = 无
  /// 精确偏移（v127 前的旧书签 / 拿不到页范围），跳转回退 [normCharOffset] 分数。
  /// 漫画 / PDF 书签按页记，恒 -1。
  IntColumn get charOffset => integer().withDefault(const Constant(-1))();

  /// v127：在线漫画书签所在章的稳定键（`MangaChapterStates.chapterKey`，Mihon 下是
  /// 章 url）。章下标会随源更新漂移，按键找章；本地卷 / EPUB / PDF 为 null。
  TextColumn get chapterKey => text().nullable()();

  /// v188：用户给书签起的标题。NULL = 没起过，各处按 [label] / 章名显示自动标题。
  /// 不覆写 [label]：它是加书签时的自动标题，也是正文批注的载体（`✎ 批注\n「原文」`，
  /// 见 app 端 `isReaderAnnotation`），用户标题混进去两者就分不清了。
  TextColumn get customTitle => text().nullable()();

  /// v188：用户给书签写的备注（可多行）。NULL = 没有。
  TextColumn get note => text().nullable()();

  /// v188：[customTitle] / [note] 这一组的 LWW 戳（epoch 毫秒）。0 = 从没编辑过；带戳的
  /// NULL = 编辑过又清空。备份合并按它取较新的一组；书签身份（位置 + [createdAt]）不含它。
  IntColumn get textEditedAt => integer().withDefault(const Constant(0))();
}

// ── reading_statistics ──────────────────────────────────────────────
@DataClassName('ReadingStatisticRow')
class ReadingStatistics extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get title => text()();
  TextColumn get dateKey => text()();
  IntColumn get charactersRead => integer()();
  IntColumn get readingTimeMs => integer()();

  /// v60：当日读过的**页数**（漫画 / PDF 这类以页为单位的书；EPUB 恒 0）。
  ///
  /// 页数与字数是两个独立量纲，绝不互相顶替：漫画既落 OCR 字符数（与 EPUB 同口径）
  /// 又落页数，统计页两个维度分别展示。旧库迁移补 0，跨设备聚合同步的 wire 契约
  /// 不带此列（[StatBucket] 要求两端字段集一致，加字段会让新旧端互相抛错），页数
  /// 随整库备份/恢复走。
  IntColumn get pagesRead => integer().withDefault(const Constant(0))();
  IntColumn get lastStatisticModified => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {title, dateKey},
  ];
}

// ── reading_hourly_logs ────────────────────────────���────────────────
@DataClassName('ReadingHourlyLogRow')
class ReadingHourlyLogs extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get dateKey => text()();
  IntColumn get hour => integer()();
  IntColumn get readingTimeMs => integer()();

  /// v67：写入面身份（`BookFormat.dbValue`：'epub' / 'pdf' / 'manga'）。此前没有
  /// 任何身份列，EPUB / PDF / 漫画同一小时的时长在写入时就被加成一行，永久分不开；
  /// 日级 `reading_statistics` 靠 title→format 反查能拆，时段表拆不开只因缺这列。
  /// `''` = v67 前的历史行（写入时信息已丢，如实标未区分）以及云同步里旧端贡献的
  /// 无法归因差额（见 aggregate_sync_service 的 deficit-lift）。
  TextColumn get format => text().withDefault(const Constant(''))();

  @override
  List<Set<Column>> get uniqueKeys => [
    {dateKey, hour, format},
  ];
}

// ── video_watch_statistics ──────────────────────────────────────────
@DataClassName('VideoWatchStatisticRow')
@TableIndex(name: 'idx_video_watch_statistics_title', columns: {#title})
class VideoWatchStatistics extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get title => text()();

  /// v39：视频稳定身份（[VideoBooks].bookUid）。旧表按 (title,dateKey) 键控，
  /// 同名不同视频统计互串（用户拍板根治）。迁移按 title 唯一匹配回填；同名多
  /// 视频的旧行保持 NULL（读取端按 title 回退）。v39 起写入必带。
  TextColumn get bookUid => text().nullable()();
  TextColumn get dateKey => text()();
  IntColumn get subtitleChars => integer()();
  IntColumn get watchTimeMs => integer()();
  IntColumn get lastModified => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
    // v39：唯一键从 {title,dateKey} 换 {bookUid,dateKey}——同名不同视频当天
    // 各写各行不再撞约束/互串（SQLite UNIQUE 视 NULL 互异，旧 NULL 行不冲突）。
    {bookUid, dateKey},
  ];
}

// ── video_hourly_logs ───────────────────────────────────────────────
@DataClassName('VideoHourlyLogRow')
class VideoHourlyLogs extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get dateKey => text()();
  IntColumn get hour => integer()();
  IntColumn get watchTimeMs => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {dateKey, hour},
  ];
}

// ── activity_events ─────────────────────────────────────────────────
/// v49（首页活动时间轴）：精确时间戳的事件流，喂新首页 [HomeDashboardPage] 的
/// Activity 面板（对齐 ReinaManager「8 小时前 · 1 session」精度）。与按天聚合的
/// [ReadingStatistics] / [VideoWatchStatistics] 互补——那些是「每天总量」，这张是
/// 「每次 session 一行」，保留精确时刻用于相对时间与按类别筛选。追加式，只增不改。
@DataClassName('ActivityEventRow')
@TableIndex.sql(
  'CREATE INDEX idx_activity_events_timestamp ON activity_events (timestamp_ms DESC)',
)
class ActivityEvents extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// 事件语义：'read'（读完一段）/ 'watch'（看了一段视频）/ 'added'（导入了媒体）
  /// / 'game'（galgame 游玩：时长行由前台窗口计时器写，字符行由 hook 文本累计器写）。
  TextColumn get eventType => text()();

  /// 媒体种类：'book' / 'video' / 'game'。与 [eventType] 分开，未来可扩展
  /// （如 'added' 的媒体既可能是 book 也可能是 video）。
  TextColumn get mediaType => text()();

  /// 展示标题（书名 / 视频名）。
  TextColumn get title => text()();

  /// 点击活动条打开媒体用的稳定身份：书=bookKey，视频=bookUid，导入不一定有。
  TextColumn get mediaKey => text().nullable()();

  /// 冗余的按天分组键（'YYYY-MM-DD'，本地时区），避免读取端为分组再从
  /// [timestampMs] 反算。与统计表 dateKey 同源（[statDateKey]）。
  TextColumn get dateKey => text()();

  /// 精确发生时刻（epoch 毫秒），Activity 相对时间与排序的真值。
  IntColumn get timestampMs => integer()();

  /// 本次 session 时长（毫秒），read/watch 有；added 为 null。
  IntColumn get durationMs => integer().nullable()();

  /// 本次读/看的字符数（阅读=字数，视频=字幕字数），added 为 null。
  IntColumn get charsDelta => integer().nullable()();
}

// ── preferences (key-value) ─────────────────────────────���───────────
@DataClassName('PreferenceRow')
@rawPrefAccess
class Preferences extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  /// 该行最后一次写入的毫秒戳（v84 / BUG-1502）——**跨端 LWW 的比较键**。
  ///
  /// 绝大多数偏好是设备设置、从不跨端合并，这一列对它们只是无害的记账。它存在
  /// 是因为**有些偏好行是内容**：书的改名（`override_title://` 覆盖行，BUG-1488）
  /// 跟着书走、必须跨端合并，而 `preferences` 原先只有 key/value 两列，合并端
  /// 无从判断「谁更新」，只能退化成 insert-if-absent —— 母设备**第二次**改名
  /// 就传不到已有 override 的子设备了。
  ///
  /// **默认 0 = 「时刻未知」，是刻意的取舍**：v84 迁移不给存量行填迁移时刻。
  /// 填迁移时刻会让「谁赢」由两台设备各自的升级时间决定（后升级的一侧无条件
  /// 覆盖先升级的一侧，用户什么都没做却发生覆盖）；取 0 则存量行彼此平局，
  /// 而 LWW 的平局规则是「保留本机」——正好等于升级前的 insert-if-absent 行为，
  /// 零回归；任何一侧**真正改过一次名**之后（时刻 > 0）立刻胜出。同理，旧对端
  /// 发来的无时刻数据一律按 0 收，永远不会覆盖本机改过的名字。
  ///
  /// 写入方：[FushiDatabase.setPref] / `setPrefs` / `compareAndSetPref` 填
  /// `now`；跨端采纳走 [FushiDatabase.setPrefIfNewer]，**填对端的时刻而不是
  /// now**（填 now 会让本机永远最新，母设备的下一次改名再也传不进来）。
  IntColumn get updatedAt => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {key};
}

// ── dictionary_metadata ─────────────────────────────────────────────
@DataClassName('DictionaryMetaRow')
class DictionaryMetadata extends Table {
  TextColumn get name => text()();
  TextColumn get formatKey => text()();
  IntColumn get order => integer()();
  TextColumn get type => text().withDefault(const Constant('term'))();
  TextColumn get metadataJson => text().withDefault(const Constant('{}'))();
  TextColumn get hiddenLanguagesJson =>
      text().withDefault(const Constant('[]'))();
  TextColumn get collapsedLanguagesJson =>
      text().withDefault(const Constant('[]'))();

  /// v96：用户**显式展开**这本词典的语言列表（BCP-47，与 [collapsedLanguagesJson]
  /// 同形）。BUG-2158。
  ///
  /// 为什么必须是独立的第二列而不是把 collapsed 当布尔用：折叠有**三**个态，
  /// 一个列表只装得下两个。
  ///   * 在 collapsed 名单里 → 显式折叠；
  ///   * 在本名单里 → 显式展开；
  ///   * 两个名单都不在 → **继承**（自动展开窗口 + 全局 `collapse_dictionaries`）。
  /// 修复前只有 collapsed 一个名单，「不在名单里」被 UI 当成「展开」呈现（那个
  /// unfold_more / unfold_less 双态按钮），实际却是「继承」——而全局默认是折叠，
  /// 于是用户给自动展开窗口之外的词典点「展开」，视觉上毫无反应。UI 在撒谎。
  ///
  /// 两个名单**互斥**，由唯一写入点 `DictionaryRepository.setDictionaryCollapseState`
  /// 维持；读取侧（[Dictionary.isCollapsed]）仍把「显式展开」排在「显式折叠」之前，
  /// 所以即使外部写入弄出重叠，行为也是确定的而不是未定义。
  ///
  /// 存量数据零迁移：旧库升级后本列为 `[]` = 全部继承 = 逐字节保持 v96 前的行为。
  TextColumn get expandedLanguagesJson =>
      text().withDefault(const Constant('[]'))();

  /// v87：用户**手动指定**的词典内容语言（BCP-47，如 `ja` / `zh-Hant`）。
  ///
  /// null = 未指定，按自动来源推断（yomitan `index.json` 的 `sourceLanguage`，
  /// 落在 [metadataJson] 里）。非 null 为用户覆盖，压过一切自动判断。
  ///
  /// 为什么不塞进 [metadataJson]：重导/在线更新词典时 metadata 会被包内 index.json
  /// **整体重建**（见 `dictionary_import_manager` 的两处 persistDictionary），
  /// 用户的手动指定会随之蒸发。它属于「用户设置」，必须与 hidden/collapsedLanguages
  /// 走同一条继承通道（`preservedSettings`）。
  TextColumn get languageOverride => text().nullable()();

  /// v101：用户给词典起的**显示名**（改名）。null / 空 = 没改过，显示 [name]。
  ///
  /// 为什么是覆盖列而不是改 [name]：[name] 是本表主键，同时还是**磁盘目录名**
  /// （`dictionaryResourceDirectory/<name>`）、C++ 引擎的装载路径、查词结果里
  /// 的 `dictName`，并被一串东西当外键使用——每词典自定义 CSS 的 map key、
  /// 样式规则的 `dictionaryName`、弹窗的 `data-dictionary` 选择器、词典媒体
  /// URL 的 `dictionary=` 参数、Anki 的 `{single-glossary-<名>}` token、
  /// 存储占用条目 id、同步资产名。改 [name] 会让上述全部静默失配（用户样式
  /// 丢失、图/音 404、已配置的制卡字段失效），所以真名冻结，只加显示层覆盖。
  ///
  /// 为什么不塞进 [metadataJson]：同 [languageOverride] 的理由——重导/在线更新
  /// 时 metadata 被包内 index.json 整体重建，用户设置会蒸发。它属于「用户设置」，
  /// 走 `preservedSettings` 继承通道。
  TextColumn get displayName => text().nullable()();

  @override
  Set<Column> get primaryKey => {name};
}

// ── remote_dictionary_metadata ──────────────────────────────────────
/// v153：已配对 `fushi_server`（或当 host 的 Fushi）上**托管的词典**在本机的目录行，
/// 让每个配置（Profile）不下载也能选用服务器上的词典（设计：
/// `.worktrees/coordination/briefs/server-dictionaries.md`）。
///
/// 与 [DictionaryMetadata] 同形但**刻意分表**：`dictionary_metadata` 的行存在性就是
/// 「这本词典装在本机」（BUG-1994），服务器词典插进去会被当成已安装、被引擎去 load
/// 一个不存在的目录。这里的行只代表「这台 host 上有这本」。
///
/// 两组列的写者不同：
/// * 目录列（[type] / [formatKey] / [revision] / [displayName] / [sourceLanguage] /
///   [lastSeenAt] / [missingSince]）只由目录刷新（`RemoteDictionaryCatalogService`
///   拉 `/api/library/dictionaries` 后对账）写；
/// * 配置列（[order] / [hidden]）属于激活配置，和 `dictionary_metadata.order` /
///   `hiddenLanguagesJson` 同一套快照 / 应用（`remote_dictionary_meta` 类别）。目录
///   刷新的 upsert 冲突时**不碰**它们。
///
/// 身份 = ([hostId], [name])：[name] 是 host 上的真名（冻结主键，查词请求的
/// `dictionaries` 名单按它点名），[hostId] 是配对时记下的 host 稳定 id（老条目没有
/// hostId 时用地址 origin 充当）。设备本地：hostId 只在本机的配对里有意义，不进备份。
@DataClassName('RemoteDictionaryMetaRow')
class RemoteDictionaryMetadata extends Table {
  TextColumn get hostId => text()();
  TextColumn get name => text()();

  /// 与 `dictionary_metadata.type` 同值域（`term` / `frequency` / `pitch` / `kanji`）。
  TextColumn get type => text().withDefault(const Constant('term'))();

  /// host 报的导入格式（如 `yomichan`）；老 host 不报为 null。
  TextColumn get formatKey => text().nullable()();

  /// 词典包版本（Yomitan `index.json` 的 `revision`）；host 不报为 null。
  TextColumn get revision => text().nullable()();

  /// host 上用户起的显示名；没改过为 null。
  TextColumn get displayName => text().nullable()();

  /// 词头语言（BCP-47，host 侧 `languageOverride` 优先，其次 index.json）；未知为 null。
  TextColumn get sourceLanguage => text().nullable()();

  /// 最近一次在 host 目录里看见它的时刻（ms）。
  IntColumn get lastSeenAt => integer()();

  /// 从 host 目录里消失的时刻（ms）；null = 上次刷新时还在。行不删：配置的顺序 / 开关
  /// 留着，词典回来时原样生效。
  IntColumn get missingSince => integer().nullable()();

  /// 配置拥有：与本机词典混排的管理页顺序（与 `dictionary_metadata.order` 同一数轴）。
  IntColumn get order => integer()();

  /// 配置拥有：这个配置是否关掉了它（新出现的词典默认启用）。
  BoolColumn get hidden => boolean().withDefault(const Constant(false))();

  /// v154：本机给这本服务器词典起的显示名（词典管理页详情里改名）；null = 用 host 的
  /// [displayName] / [name]。**设备本地**：既不归配置（不进 `remote_dictionary_meta`
  /// 快照），也不由目录刷新写（upsert 冲突时不碰），不导出。
  TextColumn get localDisplayName => text().nullable()();

  @override
  Set<Column> get primaryKey => {hostId, name};
}

// ── dictionary_history ──────────────────────────────────────────────
@DataClassName('DictionaryHistoryRow')
class DictionaryHistory extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get position => integer()();
  TextColumn get resultJson => text()();
}

// ── clipboard_history ───────────────────────────────────────────────
// 桌面「剪贴板复制历史」——查词面板/瞬态浮窗的历史按钮读取。position 保存内存
// List 的顺序（tail=最新），content=去重后的复制文本，copiedAt=复制时刻毫秒戳。
// 建表由 database.dart onUpgrade v50 负责；写入走 ClipboardHistoryRepository 的
// replaceAll（delete + batch insert），无需 autoIncrement id。
@DataClassName('ClipboardHistoryRow')
class ClipboardHistory extends Table {
  IntColumn get position => integer()();
  TextColumn get content => text()();
  IntColumn get copiedAt => integer()();
}

// ── media tracking (Bangumi) ──────────────────────────────────────
/// 本地媒体/合集与外部条目的显式稳定映射。
///
/// 自动记录绝不按标题静默猜条目：用户确认一次映射后，播放/阅读事件只按
/// `(provider, media_type, media_key)` 命中本表。`progress_mode` 决定本地进度如何
/// 翻译到远端：episode（动画章节）/ chapter（书籍话数）/ volume（书籍卷数）。
@DataClassName('MediaTrackingMappingRow')
class MediaTrackingMappings extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get provider => text().withDefault(const Constant('bangumi'))();
  TextColumn get mediaType => text()();
  TextColumn get mediaKey => text()();
  TextColumn get mediaTitle => text()();
  TextColumn get kind => text()(); // anime / novel / manga
  IntColumn get subjectId => integer()();
  TextColumn get subjectName => text()();
  TextColumn get progressMode => text()(); // episode / chapter / volume

  /// 本地 0-based 序号加此偏移后得到远端 1-based 进度。单卷书可直接把卷号填在
  /// offset，并在完成事件里传 localProgress=0。
  IntColumn get progressOffset => integer().withDefault(const Constant(1))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  /// v150: how the link was made: `manual` (picked by the user), `id` (from
  /// an id another source gave, e.g. MAL or MangaBaka → AniList), `auto` (title
  /// match ≥ 0.90), `suggestion` (a title match the user approved). Null for
  /// links made before v150.
  TextColumn get linkSource => text().nullable()();

  /// v150: title match score (0..1) for `auto` / `suggestion` links.
  RealColumn get confidence => real().nullable()();

  /// v152: what a send of this link last succeeded with, in the site's units
  /// (after [progressOffset]): the highest progress, or for a `status` link
  /// the last status. The catch-up compares local progress with it (and with
  /// a queued row) instead of a time watermark, so progress that arrives late
  /// with an old timestamp is still sent once. Null = nothing sent yet (a new
  /// or changed link). -1 = a link made before v152, nothing recorded: the
  /// first catch-up takes the current progress as sent when the old
  /// watermark had covered it, and queues it otherwise.
  IntColumn get sentProgress => integer().nullable()();

  /// v152: a send of this link succeeded with `completed` (see
  /// [sentProgress]).
  BoolColumn get sentCompleted =>
      boolean().withDefault(const Constant(false))();

  @override
  List<Set<Column>> get uniqueKeys => [
    {provider, mediaType, mediaKey},
  ];
}

/// v150: title matches waiting for the user (score 0.60–0.90, or a close
/// second). One row per local item × provider × remote subject. Dismissed rows
/// stay so the same match is not suggested again.
@DataClassName('MediaTrackingSuggestionRow')
class MediaTrackingSuggestions extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get provider => text()();
  TextColumn get mediaType => text()();
  TextColumn get mediaKey => text()();
  IntColumn get subjectId => integer()();
  TextColumn get subjectName => text()();

  /// `TrackingKind.value` of the remote subject (novel / manga).
  TextColumn get subjectKind => text()();
  RealColumn get score => real()();

  /// Provider facts for the review UI (titles, authors, totals, cover). JSON.
  TextColumn get detailsJson => text().withDefault(const Constant('{}'))();
  IntColumn get createdAt => integer()();
  IntColumn get dismissedAt => integer().nullable()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {provider, mediaType, mediaKey, subjectId},
  ];
}

/// 事务性待同步队列。每个映射最多一行；新事件以 MAX(progress) + completed OR
/// 合并，离线/进程退出不会丢，且旧进度永远不能覆盖新进度。
@DataClassName('MediaTrackingOutboxRow')
class MediaTrackingOutbox extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get mappingId => integer().unique().references(
    MediaTrackingMappings,
    #id,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get progress => integer()();
  BoolColumn get completed => boolean().withDefault(const Constant(false))();
  IntColumn get attemptCount => integer().withDefault(const Constant(0))();
  IntColumn get nextAttemptAt => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();
  IntColumn get updatedAt => integer()();
}

/// v151: the do-not-track list. One row per local item the user asked not to
/// track, keyed like a link (`TrackingMediaType.value` + media key). A
/// collection row (`video_collection` / `book_collection` + collection id)
/// covers every member, also members added later; a `remote_series` row
/// covers every episode of that media server season. Ignored items are never
/// linked automatically, queued or sent; their links stay, paused.
@DataClassName('MediaTrackingIgnoredRow')
class MediaTrackingIgnored extends Table {
  @override
  String get tableName => 'media_tracking_ignored';

  IntColumn get id => integer().autoIncrement()();
  TextColumn get mediaType => text()();
  TextColumn get mediaKey => text()();

  /// The local title when it was ignored (the "Ignored" view shows it).
  TextColumn get mediaTitle => text().withDefault(const Constant(''))();

  /// `TrackingKind.value`, when known.
  TextColumn get kind => text().nullable()();
  IntColumn get createdAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {mediaType, mediaKey},
  ];
}

/// v151: local log of sends to tracking sites (the Tracking page's
/// "Activity"), one row per outbox row marked sent or failed. Capped: only
/// the newest 500 rows are kept (trimmed on write).
@DataClassName('MediaTrackingActivityRow')
class MediaTrackingActivity extends Table {
  @override
  String get tableName => 'media_tracking_activity';

  IntColumn get id => integer().autoIncrement()();
  TextColumn get provider => text()();
  TextColumn get mediaType => text()();
  TextColumn get mediaKey => text()();
  TextColumn get mediaTitle => text()();

  /// `TrackingKind.value` of the link.
  TextColumn get kind => text()();

  /// `TrackingProgressMode.value` of the link (`status` = a game status).
  TextColumn get progressMode => text()();

  /// The remote progress (or status code) that was sent.
  IntColumn get progress => integer()();
  BoolColumn get completed => boolean().withDefault(const Constant(false))();
  BoolColumn get ok => boolean()();

  /// The error text when [ok] is false.
  TextColumn get error => text().nullable()();
  IntColumn get createdAt => integer()();
}

/// v151: media server episodes (Jellyfin / Emby / Plex) watched to the end
/// that no tracking site could be linked to from the server's ids. Listed
/// under "Needs attention" (grouped by [groupKey]) so the user can link them
/// by hand; a row is removed once its group is linked or ignored.
@DataClassName('MediaTrackingRemoteEpisodeRow')
class MediaTrackingRemoteEpisodes extends Table {
  @override
  String get tableName => 'media_tracking_remote_episodes';

  IntColumn get id => integer().autoIncrement()();

  /// `RemoteAnimeEpisode.mediaKey` (server + user + item).
  TextColumn get mediaKey => text().unique()();

  /// One link covers the group: server + series + season for episodes
  /// (`remote_series` links), the item's own key for a movie.
  TextColumn get groupKey => text()();
  TextColumn get seriesTitle => text().withDefault(const Constant(''))();

  /// The episode as the server names it, e.g. "Frieren S1E3".
  TextColumn get title => text()();
  IntColumn get seasonNumber => integer().nullable()();
  IntColumn get episodeNumber => integer()();
  BoolColumn get isMovie => boolean().withDefault(const Constant(false))();
  TextColumn get serverName => text().withDefault(const Constant(''))();
  IntColumn get watchedAt => integer()();
}

// ── epub_books ─────────────────────────────────────────────────────
@DataClassName('EpubBookRow')
@TableIndex(name: 'idx_epub_books_title', columns: {#title})
@TableIndex.sql(
  "CREATE UNIQUE INDEX idx_epub_books_uid ON epub_books (uid) WHERE uid != ''",
)
class EpubBooks extends Table {
  // bookKey = sanitizeTtuFilename(title): the cross-device book identity.
  TextColumn get bookKey => text()();

  /// v81（P3 Stage 1，数据层重构 2026-08）：书的**本机稳定身份**。bookKey 由
  /// 用户可见可改的标题派生（改名 = 身份变 = 十来张子表连坐改键，这正是它当
  /// 头号根因的原因）；本列是导入时生成一次、此后永不变的机器局域 uid
  /// （`book_<rowid/时刻>` 形，[generateEpubBookUid]），为后续把
  /// ReaderPositions/Bookmarks/RevealedImages/BookCustomCss 等子表键切过来
  /// （Stage 1b）与最终支持改名铺地基——v39 给视频先落 bookUid 列、v76 展示层
  /// 才收尾的同款两步走。**wire/sync/备份仍走 bookKey**（title 派生键契约冻
  /// 结），本列不进 wire；跨库合并经 bookKey 对齐后各自保留本机 uid。
  /// 唯一性由独立唯一索引保证（迁移路径 ADD COLUMN 不能带 UNIQUE）；插入时
  /// 未携带则由 [insertEpubBook] 单点自动生成，调用方零改动。
  TextColumn get uid => text().withDefault(const Constant(''))();
  TextColumn get title => text()();
  TextColumn get author => text().nullable()();
  TextColumn get coverPath => text().nullable()();
  TextColumn get epubPath => text()();
  TextColumn get extractDir =>
      text().map(const OptionalStoredPathConverter())();
  IntColumn get chapterCount => integer()();
  TextColumn get chaptersJson => text()();

  /// 目录：`[{title, href, children?}]`，卷下的章在 `children` 里（叶子不写这个键）。
  /// 编解码只在引擎 `epub_toc_json.dart`；更早导入的书只有顶层。
  TextColumn get tocJson => text().nullable()();

  /// v194：这本书由 TXT 转来时用的章节写法（JSON，编解码见引擎 `TextChapterRule.encode`
  /// / `tryDecode`）。正文丢了、拿原 TXT 再导入恢复时按它重新分章，章号与阅读位置才
  /// 不变。NULL = 不是 TXT 转的，或 v194 之前导入。
  TextColumn get textChapterRule => text().nullable()();
  TextColumn get sourceMetadata => text().nullable()();

  /// 条目的**原始入库时刻**（毫秒）：跨设备保留、用户可见——书架「导入时间」排序、
  /// 「最近阅读」对没读过的书的回落键、合集组内回退序都按它。互联下载的书写对端的
  /// 入库时刻（BUG-3452），所以它**不是**「本机从什么时候起拥有这本书」，那件事见
  /// [localAddedAt]。
  IntColumn get importedAt => integer()();

  /// v118：本机**开始拥有**这本书的时刻（毫秒）。与 [importedAt] 是两个事实：
  /// 互联下载把 importedAt 写成对端入库时刻，而删除墓碑仲裁（「删除发生在本机
  /// 拥有之后才管得着它」，BUG-2044）与首页「最近添加」要的是本机落地那一刻——
  /// 共用一列时，对端早已入库、本机刚下载的书会被第三台设备在其间的「从所有设备
  /// 删除」追着弹确认，也进不了「最近添加」。
  ///
  /// 设备本地语义：不进互联 / 云同步 wire。备份按整行随包、恢复时保留备份内的值
  /// （恢复 = 重现快照时刻的拥有事实，见 `FushiDatabase.insertEpubBook`）。写入
  /// 单点是 [FushiDatabase.insertEpubBook]（未携带 → 当时 now）；此后不再改写。
  /// null = 时刻未知（墓碑仲裁按「无从仲裁」处理，宁可多问一次）。v118 迁移以
  /// importedAt 回填存量行。
  IntColumn get localAddedAt => integer().nullable()();

  /// v87：书的内容语言（BCP-47，如 `ja` / `zh-Hant`），决定正文用哪条字体链。
  ///
  /// 导入时从 EPUB OPF 的 `dc:language` 回填（`EpubParser` 早就解析出来了，此前
  /// 无人消费）；用户可在书籍设置里手动改，手动值压过自动值。null = 既没解析到
  /// 也没指定 → 阅读器不写 `font-family`，保持浏览器默认（不猜，见
  /// `content_font_chain.dart`）。
  ///
  /// 与 [mangaReadingMode] 同款「null=自动 / 非 null=用户覆盖」语义。
  TextColumn get language => text().nullable()();

  /// 书身份格式判别（PDF 阅读器 Phase 1）：`'epub'`（默认，含 EPUB / TextToEpub /
  /// 有声书配对壳）、`'pdf'`（pdfrx 渲染的真 PDF）或 `'manga'`（漫画 OCR，第三种书）。
  /// 默认 `'epub'` 让既有全部行零破坏（Never break userspace，v51 迁移 addColumn 自动
  /// 回填），书架/进度/删除按此列区分而非另建平行表。PDF 行：`format='pdf'`、
  /// `epubPath`=PDF 绝对路径、`extractDir`=占位、`chapterCount`=页数、`chaptersJson`=`'[]'`。
  TextColumn get format => text().withDefault(const Constant('epub'))();

  /// 漫画阅读模式覆盖（漫画 OCR，v53）：`null`=按页图长宽比自动判定（默认，横长跨页
  /// 走 `'spread'` 双页布局、纵长走 `'webtoon'` 长条纵向连读）；非 null 为用户手动覆盖，
  /// 取值 `'spread'`（跨页/翻页）或 `'webtoon'`（长条纵向）。仅 `format='manga'` 的行有意义，
  /// 其它书身份恒 null。null 语义即「跟随自动判定」，与显式取值区分。
  TextColumn get mangaReadingMode => text().nullable()();

  /// 书「读完」的时间戳（用户手动标记，或读到全书末尾自动写入）；null = 未完成。
  /// 镜像视频的看完标记（`video_progress.completed_at`），书架概览「Completed」统计用。跳过后记/附录的
  /// 读者靠手动标记即可计入完成，不再受「必须读到最后一字」限制。
  DateTimeColumn get completedAt => dateTime().nullable()();

  /// v187 段 4（外部 PR #4958）：[completedAt] 这一标记最后一次被写的时刻（epoch 毫秒），跨设备
  /// 同步「读完」标记的 LWW 戳——与视频的 `video_progress.completed_stamp_at` 同形。
  /// 0 = 本机从没写过这本书的标记；带戳的 null [completedAt] = 显式取消过读完，清除因此
  /// 也能跨设备收敛。
  ///
  /// 只经数据库层的读完标记写口写（`setEpubBookCompleted` / `markEpubBookCompletedIfUnset`
  /// / `landEpubBookCompleted`；`insertEpubBook` 收到带标记的行时同样盖戳）：本机写盖
  /// `localSyncStampAfter`，落地对端值取对端戳（`syncStampToLand`），标记与戳在同一条语句
  /// 里落，没有不盖戳的写法（守卫 `epub_book_finish_mark_single_writer_test.dart`）。v187
  /// 迁移段 4 把存量已读完的行回填成 `completed_at` 的毫秒值，旧版里标的读完首次同步就能压过
  /// 从没标过的设备。
  IntColumn get completedStampAt => integer().withDefault(const Constant(0))();

  /// TODO-817：归属的网络/本地来源库（[MediaSources].id）。可空 = 手动导入无来源。
  /// onDelete:setNull = 移除来源时保留书目（归 NULL），不连坐删条目。
  IntColumn get sourceId => integer().nullable().references(
    MediaSources,
    #id,
    onDelete: KeyAction.setNull,
  )();

  /// v115（排行榜作品匹配）：OPF `dc:identifier` 里解析出的 ISBN，**统一存 ISBN-13**
  /// （ISBN-10 转换后存），校验位不对的一律不存。null = 包里没有合法 ISBN、或是
  /// v115 前导入且尚未回填（`backfillEpubIsbns` 只读 OPF 回填，不重新导入）。
  /// 规范化唯一口径见 `fushi_engine/epub/isbn.dart` 的 `normalizeIsbn13`。
  TextColumn get isbn => text().nullable()();

  @override
  Set<Column> get primaryKey => {bookKey};
}

// ── book_tags ──────────────────────────────────────────────────────
@DataClassName('BookTagRow')
class BookTags extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().unique()();
  IntColumn get colorValue =>
      integer().withDefault(const Constant(0xFF9E9E9E))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  IntColumn get createdAt => integer()();
}

// ── tag_assignments（v79：五张标签映射表合一） ─────────────────────
/// 标签 ↔ 宿主 的统一多对多映射，取代 v79 前的五张同形表
/// （book/srt/video/collection/galgame *_tag_mappings）。标签定义仍是共享的
/// [BookTags] 池。
///
/// 设计拍板（2026-08 数据层重构，用户令合并并重新决策差异）：
///  - **[mediaKind] + [entryKey] 逻辑外键**（仓库既定惯例，同
///    [ShelfEntries].entryKey / [MediaCollectionItems].entryKey）：epub=bookKey /
///    srt=SrtBooks.uid（v79 起弃本机自增 int id，换跨设备稳定的 uid）/
///    video=bookUid / collection=MediaCollections.id 字符串化 / game=Galgames.id。
///    宿主删除经各删除路径显式清理（不再依赖五张表各自的 DB cascade），读取期
///    过滤兜底；[tagId] 对 [BookTags] 的真 FK 保留（删标签仍 cascade）。
///  - **[addedAt] 统一都记**：记的是「何时打的标签」这一事实，写入成本为零。
///    旧决策让 game/collection 不带时钟（怕被误读成在同步），代价是把「不进
///    sync」编码进表的形状里、真要同步时只能回填 0 丢失真实时间。五个 kind
///    现在都进互联标签同步（`fushi_engine/sync/tag_sync.dart`，game 经游戏跨端
///    身份换算、collection 按合集自然键）。旧行迁移填 0（最古 add，语义同旧
///    book/video 表）。
///  - 墓碑不变：[BookTagMembershipTombstones] 本就是 (itemKey, mediaType,
///    tagName) 通用形，天然覆盖全部 kind。
@DataClassName('TagAssignmentRow')
@TableIndex(name: 'idx_tag_assignments_tag_id', columns: {#tagId})
class TagAssignments extends Table {
  /// 宿主种类：'epub' | 'srt' | 'video' | 'collection' | 'game'。
  TextColumn get mediaKind => text()();

  /// 宿主稳定身份（值域见类 doc）。
  TextColumn get entryKey => text()();

  IntColumn get tagId =>
      integer().references(BookTags, #id, onDelete: KeyAction.cascade)();

  /// 该映射被加入的毫秒戳（epub/video 域是 LWW-element-set 的 add 时钟——与
  /// [BookTagMembershipTombstones].deletedAt 比较决定 add-wins/remove-wins）。
  IntColumn get addedAt => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {mediaKind, entryKey, tagId};
}

// ── profiles ────────────────────────────────────────────────────────
@DataClassName('ProfileRow')
@TableIndex.sql(
  "CREATE UNIQUE INDEX idx_profiles_uid ON profiles (uid) WHERE uid IS NOT NULL AND uid != ''",
)
class Profiles extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().unique()();

  /// v117：profile 的全局身份（UUIDv7）。不同设备上的同一个本机自增 id 不代表同一个 profile；
  /// SRS 的一切行与同步路径都用它（docs/specs/2026-10-14-fushi-srs-design.md 铁律 E）。
  /// 迁移时为存量行生成；可空只为兼容迁移顺序，读取方经 FushiDatabase.profileUidOf 惰性补齐。
  TextColumn get uid => text().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
}

// ── profile_settings ────────────────────────────────────────────────
@DataClassName('ProfileSettingRow')
@TableIndex(name: 'idx_profile_settings_profile', columns: {#profileId})
class ProfileSettings extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get profileId =>
      integer().references(Profiles, #id, onDelete: KeyAction.cascade)();
  TextColumn get category => text()();
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {profileId, category, key},
  ];
}

// ── media_type_profiles ─────────────────────────────────────────────
@DataClassName('MediaTypeProfileRow')
@TableIndex(name: 'idx_media_type_profiles_profile', columns: {#profileId})
class MediaTypeProfiles extends Table {
  TextColumn get mediaType => text()();
  IntColumn get profileId =>
      integer().references(Profiles, #id, onDelete: KeyAction.cascade)();

  @override
  Set<Column> get primaryKey => {mediaType};
}

// ── book_profiles ───────────────────────────────────────────────────
@DataClassName('BookProfileRow')
@TableIndex(name: 'idx_book_profiles_profile', columns: {#profileId})
class BookProfiles extends Table {
  TextColumn get bookKey => text()();
  IntColumn get profileId =>
      integer().references(Profiles, #id, onDelete: KeyAction.cascade)();

  @override
  Set<Column> get primaryKey => {bookKey};
}

// ── language_profiles ───────────────────────────────────────────────
// 「这种内容语言用哪个 Profile」。与 [MediaTypeProfiles] 同构、同性质：都是
// Profile 的自动解析绑定，只是路由键不同（语言 vs 媒体类型）。
//
// [languageTag] 是**归一化后**的键（`normalizeLanguageBinding`：保留 language +
// script、丢 region，如 `ja` / `zh-Hant`），不是内容语言列里的原始 BCP-47 串。
// 写入与查询两侧都必须过那个函数，否则用户绑了 `ja` 而书里写 `ja-JP` 会静默
// 不生效。
@DataClassName('LanguageProfileRow')
@TableIndex(name: 'idx_language_profiles_profile', columns: {#profileId})
class LanguageProfiles extends Table {
  TextColumn get languageTag => text()();
  IntColumn get profileId =>
      integer().references(Profiles, #id, onDelete: KeyAction.cascade)();

  @override
  Set<Column> get primaryKey => {languageTag};
}

// ── sync_baselines ──────────────────────────────────────────────────
// 每本书每个同步维度「上次同步成功时双方一致的版本」（共同祖先），
// 用于三方分叉检测。assetKey = sanitizeTtuFilename(book.title)（跨设备稳定）。
// 同一张「键 × 维度 → 版本号」表也装另外两本同步账：删除推送账本（`deletion.push.*`）与
// 通知的已读 / 清除时刻（`notice.*`，引擎 `updates/notice_state_ledger.dart`）。
@DataClassName('SyncBaselineRow')
class SyncBaselines extends Table {
  TextColumn get assetKey => text()();
  TextColumn get dimension => text()(); // 'progress'（Phase 2 再加 'audiobook'）
  IntColumn get baseVersion => integer()();

  @override
  Set<Column> get primaryKey => {assetKey, dimension};
}

// ── video_books ─────────────────────────────────────────────────────
/// 视频库的一行（v183 起不含观看进度：进度在 `video_progress`，由引擎
/// `VideoProgressStore` 独写）。读一律走视图 `video_book_entries`（
/// 行类 `VideoBookRow`，带上本行 `(book_uid, 0)` 的进度投影）；本表的行类
/// [VideoBookRecord] 只在写口与迁移里出现。
///
/// `video_path` 上的索引（v187，BUG-5878）：入库判重 / 认搬家 / 按路径反查都是库内形态的
/// 等值查（`FushiDatabase.videoBooksAtStoredPaths`），路径写法唯一（根外路径存规范形，
/// `ExternalPath`），一条索引查就够，不整表扫。
@DataClassName('VideoBookRecord')
@TableIndex(name: 'idx_video_books_video_path', columns: {#videoPath})
class VideoBooks extends Table {
  /// 最近一次导入的分组选择（schema v98）；来源删除后仍保留目录/作品模式。
  /// NULL 是旧视频，按作品模式处理；存在来源时以来源当前设置为准。
  TextColumn get videoGroupingMode => text().nullable()();

  // Primary key is book_uid (content-derived), aligned with the name-PK model
  // (EpubBooks keys on bookKey). No autoincrement id: a video book's identity
  // is its book_uid so it stays stable across devices/reimports.
  TextColumn get bookUid => text()();
  TextColumn get title => text()();
  TextColumn get videoPath => text().map(const OptionalStoredPathConverter())();

  /// v88：视频的内容语言（BCP-47），决定字幕用哪条字体链。
  ///
  /// null = 未指定 → 字幕层退回「当前字幕轨的 language」，再没有则用历史兜底链。
  /// 非 null 为用户手动指定，压过字幕轨声明——外挂 SRT 基本都不带语言标记，
  /// 而内嵌轨的 language 又常被打包者写错，所以必须留一个用户说了算的入口。
  TextColumn get language => text().nullable()();

  /// 字幕来源四态（[StoredSubtitleSource]：关闭 / 内嵌轨 / 本地字幕文件；NULL = 无偏好）。
  TextColumn get subtitleSource =>
      text().nullable().map(const StoredSubtitleSourceConverter())();
  TextColumn get subtitleFormat => text().nullable()();
  IntColumn get embeddedSubtitleTrack => integer().nullable()();
  TextColumn get coverPath =>
      text().nullable().map(const StoredPathConverter())();

  /// 导入时间（毫秒戳，同 [EpubBooks].importedAt / [SrtBooks].importedAt int
  /// 范式）；null = 旧数据无导入时间。v57 前是 drift DateTime（Unix 秒存储），
  /// v57 迁移统一为 int 毫秒。互联下载登记镜像 host 的值（BUG-2463），所以它是
  /// 「原始入库时刻」，不是「本机从什么时候起拥有」——后者见 [localAddedAt]。
  IntColumn get importedAt => integer().nullable()();

  /// v118：本机开始拥有这条视频的时刻（毫秒，设备本地，同 [EpubBooks.localAddedAt]
  /// 的语义与理由）。写入单点 [FushiDatabase.upsertVideoBook]：插入时未携带 → now；
  /// 冲突转更新时永不改写（重复登记同一 bookUid 不算重新拥有）。v118 迁移以
  /// importedAt 回填存量行；importedAt 为 null 的旧行仍为 null（时刻未知）。
  IntColumn get localAddedAt => integer().nullable()();

  /// m3u8 多集播放列表 JSON：`[{title,path,positionMs}]`。Dart 侧是
  /// [StoredPlaylistEntry] 列表（`path` 是 [StoredPath]）。单视频导入时为 null。
  TextColumn get playlistJson =>
      text().nullable().map(const StoredPlaylistConverter())();

  /// 当前播放到的集索引（对应 [playlistJson] 数组下标）；单视频恒 0。
  IntColumn get currentEpisode => integer().withDefault(const Constant(0))();

  /// TODO-817：归属的网络/本地来源库（[MediaSources].id）。可空 = 手动导入无来源。
  /// onDelete:setNull = 移除来源时保留视频（归 NULL），不连坐删条目。
  IntColumn get sourceId => integer().nullable().references(
    MediaSources,
    #id,
    onDelete: KeyAction.setNull,
  )();

  /// TODO-1157：流媒体书的重开规格（JSON）。非空当且仅当这是一条「粘贴 URL 导入」的
  /// 流媒体书（判据以 [videoPath] 是 http/https 为准，本列只补 videoPath 装不下的
  /// 外挂字幕 URL / 防盗链 header）：`{subtitleUrl,subtitleFileName,referer,userAgent}`。
  /// 本地文件视频恒 null。存的是「原始粘贴 URL」侧信息，重开时据此重建
  /// UrlStreamVideoClient（YouTube 按 videoPath 重解析），使流媒体像本地视频一样入库、
  /// 在书架持久、可重复打开。null = 无外挂字幕/header 的直链流或本地视频。
  TextColumn get streamSpecJson => text().nullable()();

  /// v187：「已归档」时刻（毫秒）——用户选了「删除文件，保留记录与封面」：本机原件（含 sidecar
  /// 字幕）已删，条目连同封面 / 刮削资料 / 观看记录 / 合集成员关系留作纪念。NULL = 没归档。
  ///
  /// 与「文件缺失」是两回事：缺失是本机文件意外不见了（盘没挂、被挪走），归档是用户故意
  /// 删的。书架据此画「已归档」、点开进详情不进播放器、不弹「资源缺失」；重扫 / 刮削 /
  /// 服务端对账 / 死条目清理都不把它当缺失条目处置。文件重新出现（重扫或重新导入认回
  /// 这一行）时由入库单一入口清掉（[VideoLibraryIntake]），用户也可以手动「取消归档」。
  ///
  /// 设备本地（与 [videoPath] 同理：本机有没有原件是本机事实），本列不进任何同步 wire。用户
  /// 可以选择把「归档 / 取消归档」这个标记同步到其他设备，那是另一个独立字段（同步账本
  /// `video_archive_marks.dart`）：对端没有原件的条目才据它落这一列。
  IntColumn get archivedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => {bookUid};
}

// （v79：video_book_tag_mappings / collection_tag_mappings 已并入
// [TagAssignments]，旧表只活在迁移阶梯的冻结 SQL 里。）

// ── favorite_words ──────────────────────────────────────────────────
/// 查词弹窗「收藏」的词条（书内阅读与视频共用同一套，按 [sourceType] 区分）。
/// 存完整词条（expression/reading/glossary）以支持「再次打开显示已收藏 ✓」的
/// 去重判定与「取消收藏」删除；同时按 dateKey + sourceType 计入各自统计。
@DataClassName('FavoriteWordRow')
@TableIndex(name: 'idx_favorite_words_source_type', columns: {#sourceType})
class FavoriteWords extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get expression => text()();
  TextColumn get reading => text().withDefault(const Constant(''))();
  TextColumn get glossary => text().withDefault(const Constant(''))();
  TextColumn get sourceType => text()(); // 'book' | 'video'
  // TODO-1252：收藏归属的书 / 视频身份（[bookKey] 存书身份 / 视频 bookUid，[title] 存
  // 书 / 视频标题），在收藏那一刻从阅读器 / 视频页的书上下文写入，供统计页 per-book /
  // per-video tile 按 [title] 聚合展示「收藏 N」（与查词 / 制卡 tile 同源同样式）。
  // uniqueKey 不变（仍 {expression, reading, sourceType} 全局去重）→ 汇总面板计数与
  // 云同步 / 备份合并契约完全不变；无书上下文（首页 / 独立查词 / 歌词 / 外部覆盖窗 /
  // 同步回灌）时 [title]='' → 只进汇总，不落任何 per-book / per-video tile。收藏是可
  // 增删的集合（取消收藏即删行），tile 聚合活行 → 取消收藏后该书计数自然回落。
  TextColumn get bookKey => text().nullable()();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get dateKey => text()();
  IntColumn get createdAt => integer()();

  // v114：收藏时的上下文——查词所在的原句 [sentence] 与定位锚点。锚点口径与收藏句
  // （`FavoriteSentence`）逐字段相同：书 = 章节下标 + 章内归一化字符偏移 / 长度；
  // 视频 = 集下标 + cue 起点毫秒 / 时长毫秒（存进同名两列，**非字符偏移**）。收藏夹
  // 据此展示原句、跳回原文、截音频，批量制卡时作例句。无上下文的来源（首页查词 /
  // 外部覆盖窗 / 同步回灌 / 存量行）为 '' / null。不进唯一键。
  TextColumn get sentence => text().withDefault(const Constant(''))();
  IntColumn get sectionIndex => integer().nullable()();
  IntColumn get normCharOffset => integer().nullable()();
  IntColumn get normCharLength => integer().nullable()();

  /// v187：收藏那一刻 [sentence] 时间窗内主 / 副字幕流的原文（`{primary-subtitle}` /
  /// `{secondary-subtitle}`，拍板台 `design-favorite-mining-subtitle-tracks`）。批量制卡据此
  /// 与即时制卡一样带双字幕。只有带字幕流的来源（视频页）写；其余来源与 v187 之前的存量行
  /// 为 NULL（不回填）。口径与 `FavoriteSentences.primarySubtitle` 相同，设备本地（同
  /// [sentence]，收藏词的上下文不进同步 wire）。
  TextColumn get primarySubtitle => text().nullable()();
  TextColumn get secondarySubtitle => text().nullable()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {expression, reading, sourceType},
  ];
}

// ── favorite_sentences（v166）───────────────────────────────────────
/// 收藏句（阅读器 / 有声书 / 视频 / 游戏 / 漫画 / 音乐 / 网页视频共用，按 [source]
/// 区分）。v166 之前存在偏好 `favorite_sentences` 的一整段 JSON 里，每次读都要在
/// 主 isolate 解码整段（实测大库 425 KB、27.6 ms，拍板台 design-nmv-stats-main-isolate）。
/// 模型与跨设备内容身份见 `FavoriteSentence` / `FavoriteSentenceRepository.itemKeyOf`
/// （正文 + 出处 + 章节 + 锚点；[id] 只是本机身份）。同步 wire
/// （`AggregateSnapshot.favoriteSentences`）仍是原 JSON 形状，字节不变。
@DataClassName('FavoriteSentenceRow')
class FavoriteSentences extends Table {
  TextColumn get id => text()();
  TextColumn get sentence => text()();
  TextColumn get bookTitle => text().withDefault(const Constant(''))();
  TextColumn get chapterLabel => text().nullable()();

  /// 收藏时刻（`DateTime.microsecondsSinceEpoch`）：wire 上的 ISO 串精确到微秒，
  /// 存微秒才能原样写回。
  IntColumn get createdAtUs => integer()();
  TextColumn get bookKey => text().nullable()();
  IntColumn get sectionIndex => integer().nullable()();
  IntColumn get normCharOffset => integer().nullable()();
  IntColumn get normCharLength => integer().nullable()();
  TextColumn get color => text().nullable()();

  /// [color] 最后一次被用户改的时刻（微秒，v167，BUG-5081）：同步 / 备份合并按内容键
  /// 去重时，颜色取这个时钟较新的一侧（LWW）；NULL = 收藏后没改过色，时钟按
  /// [createdAtUs] 算。没有它，同一条收藏两端 createdAt 相同、合并各留本机行，改色
  /// 永远传不到别的设备。
  IntColumn get colorUpdatedAtUs => integer().nullable()();
  TextColumn get source => text().withDefault(const Constant('book'))();
  TextColumn get dateKey => text().nullable()();
  TextColumn get expression => text().nullable()();
  TextColumn get reading => text().nullable()();

  /// 收藏时句子所在条目的**远端来源身份**（v179，BUG-5402）：从没入库的远端条目
  /// （媒体服务器浏览页直接串流、互联对端……）收藏时记下播放客户端的
  /// `RemoteLibrarySource.remoteLibrarySourceId`（Jellyfin / Emby =
  /// `jellyfin:<地址>|<用户>`、Plex = `plex:<机器>|<账号>`，与
  /// `MediaServerConfig.sourceId` 同口径）。[bookKey] 此时是该来源内的条目 id，
  /// Plex ratingKey / Emby id 是各服务器自增数字、跨服务器会撞号，跳回原处必须按它
  /// 精确找回那一台。NULL = 本机库条目（[bookKey] 本身就是全局身份）或 v179 之前
  /// 的旧收藏。
  TextColumn get originSourceId => text().nullable()();

  /// 回到收藏时那个远端条目的**重开规格**（v180）：只靠 [originSourceId] +
  /// [bookKey] 找不回条目的来源才记——在线视频源（Aniyomi 扩展）的一集要知道是哪部
  /// 作品（作品 URL / 标题 / 封面）才能重建播放客户端，此时是与入库在线行
  /// `video_books.stream_spec_json` 同形的 JSON（`AnimeSourceBookSpec`）。媒体服务器 /
  /// 互联对端 / 云盘按条目 id 就能找回，恒 NULL。NULL 也包括 v180 之前的旧收藏。
  TextColumn get originLocator => text().nullable()();

  /// v187：收藏那一刻这句时间窗内**主字幕流**的原文（`{primary-subtitle}`，拍板台
  /// `design-favorite-mining-subtitle-tracks`）。收藏句本身出自主流还是副流，看它落在哪一列
  /// 即可；另一列是另一条流同一时间窗的原文。批量制卡据此与即时制卡、网页档队列一样带
  /// 双字幕。只有带字幕流的来源（视频页 / 网页视频）写；其余来源与 v187 之前的存量行为
  /// NULL（不回填）。wire 可选字段 `primarySubtitle`，旧版本读到会忽略。
  TextColumn get primarySubtitle => text().nullable()();

  /// v187：同一时间窗内**副字幕流**的原文（`{secondary-subtitle}`），口径同 [primarySubtitle]。
  TextColumn get secondarySubtitle => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// ── mining_statistics ───────────────────────────────────────────────
/// 制卡计数：卡片本体落在 Anki（外部），这里只按 dateKey + sourceType 记成功制卡
/// 次数，供阅读/视频统计页展示。与时长/字数统计表同构（按日期累加）。
@DataClassName('MiningStatisticRow')
class MiningStatistics extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get sourceType => text()(); // 'book' | 'video'
  TextColumn get dateKey => text()();
  IntColumn get count => integer().withDefault(const Constant(0))();

  @override
  List<Set<Column>> get uniqueKeys => [
    {sourceType, dateKey},
  ];
}

// ── lookup_mining_counters ──────────────────
/// TODO-1204 查词 / 制卡 per-book 计数（终身累加，不 trim，区别于 [MinedSentences]
/// 的 1000 条滚动历史）。[lookupCount] 每次查词 +1（顶层 / 嵌套 / 重复查各算一次，
/// 不去重）；[mineCount] 每次成功制卡 +1，与 [MiningStatistics] 的全局按日计数**并行**
/// 写（后者维持全局汇总 / 备份合并 / 云同步契约不变，Never break userspace）。
///
/// 聚合键 (title, sourceType, dateKey)：per-book 行 [title]=书 / 视频标题、[bookKey]
/// 存书身份（视频存 bookUid）；无书查词（首页 / 独立查词窗 / 歌词）[title]=''、
/// [bookKey]=null——只进统计页「查词」汇总，不落任何 per-book / per-video tile。
/// title 聚合键与统计页现有 per-book/video tile（按 title 聚合）对齐。
///
/// setLookupCount / setMineCount 用 MAX-union 语义（非累加），为将来备份合并 / 云聚合
/// 幂等重导留口（本期 sync 不接）。
///
/// [bookKey] 自 v76 起从可空改 NOT NULL DEFAULT ''，且**进唯一键**——v39 给
/// video_watch_statistics 修的「同名不同视频互串」在本表是同一个病：旧唯一键
/// {title, sourceType, dateKey} 不含身份，两个同名视频的查词/制卡计数合进同一行。
/// '' = 无书查词（title 也 ''）或 v76 前无法唯一归因的遗留行；''+title 仍在唯一键内，
/// 遗留行按 title 互不合并。迁移按 epub_books/video_books 的 title 唯一匹配回填
/// （v39 同判据），歧义保持 ''（读取端按 title 回退归并，见 stat_shared）。
@DataClassName('LookupMiningCounterRow')
@TableIndex(
  name: 'idx_lookup_mining_counters_book_title',
  columns: {#bookKey, #title},
)
class LookupMiningCounters extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get bookKey => text().withDefault(const Constant(''))();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get sourceType => text()(); // 'book' | 'video'
  TextColumn get dateKey => text()();
  IntColumn get lookupCount => integer().withDefault(const Constant(0))();
  IntColumn get mineCount => integer().withDefault(const Constant(0))();

  /// 列序 {title, sourceType, dateKey, bookKey}（而非 bookKey 打头）：唯一索引
  /// 要同时服务 add*（四列全等）与 set*/按 title 删除（三列前缀）——bookKey 打头
  /// 会让全部 title 粒度查询退化成全表扫描（sync 应用逐 record 扫两遍）。
  @override
  List<Set<Column>> get uniqueKeys => [
    {title, sourceType, dateKey, bookKey},
  ];
}

// ── mined_sentences ──────────────────────────────────────────────────
/// 制卡历史：每成功制一张卡，落一条逐条记录（与 [MiningStatistics] 的按日计数互补——
/// 计数供统计页画图，本表供「收藏夹」页跨媒体全局查看每一次制卡的句子并跳回原文）。
///
/// **不存图/音频副本**：制卡用的封面 GIF / 句子音频是临时缓存（会清），这里只存定位
/// 锚点（[bookKey]/[sectionIndex]/[normCharOffset]/[normCharLength]）。展示侧据
/// [source] 分流（书内 → 阅读器、视频 → 视频页），跳转锚点与收藏句完全同构，故
/// collections_page 可零改复用 `_openBook` / `_openVideoSentence`。
///
/// [noteId] + [ankiCollection] 是制出的那张卡的句柄（`AnkiNoteHandle`，拍板台 pr5240a）；
/// 后端没回句柄时都为 null。书内/视频制卡才有定位锚点；独立查词页 / 首页词典制卡无书无章，定位列存 null（展示为
/// 不可跳转条目，与收藏夹现有非视频纯查词条目一致）。
///
/// 释义不在本表（v191，见 mined_glossary_tables.dart）：一条约 86 KB，读它要明说
/// （`FushiDatabase.minedGlossariesOf`）。
@DataClassName('MinedSentenceRow')
class MinedSentences extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get expression => text().withDefault(const Constant(''))();
  TextColumn get reading => text().withDefault(const Constant(''))();
  TextColumn get sentence => text().withDefault(const Constant(''))();

  /// 跳转/分流来源标识，与 `kFavoriteSentenceSource*` 同值（'book' | 'video' |
  /// 'audiobook' | 'lyrics' | 'game' | 'manga' | 'music'，见 `SentenceSourceKind`）。
  TextColumn get source => text()();
  TextColumn get documentTitle => text().nullable()();
  TextColumn get chapterLabel => text().nullable()();

  /// 出处身份（按 [source] 分域）：书 / 有声书 / 歌词模式 / 漫画是 bookKey，视频是
  /// bookUid，游戏是 `galgames.id`，音乐是 `music_tracks.track_uid`。
  TextColumn get bookKey => text().nullable()();

  /// 书内章节下标；视频是集下标（单视频恒 0）。
  IntColumn get sectionIndex => integer().nullable()();

  /// **只**表示章内归一化字符偏移（书 / 有声书 / 歌词模式）。v132 前视频来源把它
  /// 复用成 cue 起点毫秒，v132 迁移已把那批值搬进 [positionMs] 并清空本列。
  IntColumn get normCharOffset => integer().nullable()();

  /// **只**表示选区字符长度（同 [normCharOffset]）。v132 前视频复用为 cue 时长。
  IntColumn get normCharLength => integer().nullable()();

  /// 媒体时间轴上的起点毫秒（视频 / 音乐；v132）。
  IntColumn get positionMs => integer().nullable()();

  /// 片段时长毫秒（与 [positionMs] 成对；v132）。
  IntColumn get durationMs => integer().nullable()();

  /// 漫画页码（0 起；v132）。
  IntColumn get pageIndex => integer().nullable()();

  /// 成功制卡带回的 note id（句柄的一半，见 [ankiCollection]）。
  IntColumn get noteId => integer().nullable()();

  /// [noteId] 出自哪一份收藏（`AnkiNoteHandle.collection`：AnkiDroid 包名 / AnkiConnect
  /// 地址 + profile / Fushi 复习，v187 段 12，拍板台 pr5240a）。存量行为 NULL = 不知道是
  /// 哪一份：只读，不能按 [noteId] 覆写 / 删除 / 打开，要按内容重新反查。
  TextColumn get ankiCollection => text().nullable()();
  TextColumn get dateKey => text()();
  IntColumn get createdAt => integer()();
}

// ── media_sources ─────────────────────────────────────────────────
/// TODO-817 网络/本地来源库：一个「来源」是一个媒体根（本地文件夹或网络根），
/// 扫描后产出多本书/视频（[EpubBooks].sourceId / [VideoBooks].sourceId 反向指向）。
///
/// 🔴 凭据红线：[configJson] **绝不裸存明文密码**。本地来源只在 iOS 上带一条安全
/// 作用域书签（`iosBookmark`，不是凭据，见 `kSourceConfigIosBookmarkKey`），其余
/// 平台恒 NULL；网络来源（SFTP/
/// FTP，TODO-1274 已接入）只存**非敏感连接参数** JSON（host/port/username/useTls）；
/// 密码/私钥经 SourceLibraryCredentialStore 以 base64 单独落 Preferences（键
/// `media_source_secret_<id>`，按行 id 隐式引用），绝不进入 configJson。
///
/// 生成行类名 `MediaSourceRow` 是 DB 层历史命名（改名需动 database.g.dart 与全部
/// DAO 签名，不值得）；app 消费侧统一用别名 `SourceLibraryRow`
/// （fushi/lib/src/media/source_library/source_library_row.dart），与 UI 媒体源
/// `abstract class MediaSource`（jidoujisho 血统）区分。表名/列名/落库值不动。
@DataClassName('MediaSourceRow')
class MediaSources extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// 显示名，默认取 rootPath 末段文件夹名。
  TextColumn get label => text()();

  /// 媒体种类：'video' | 'book'。同一文件夹可分别建 video / book 两条来源，
  /// 故不对 rootPath 加 UNIQUE。
  TextColumn get mediaKind => text()();

  /// 传输方式：'local' | 'sftp' | 'ftp' | 'http'。M0 只写 'local'，
  /// 网络取值前瞻容纳（M3 才接入）。
  TextColumn get transport => text().withDefault(const Constant('local'))();

  /// 本地绝对路径或网络根（含 scheme）。
  TextColumn get rootPath => text()();

  /// 非敏感网络连接参数 JSON（host/port/username/useTls）。**绝不裸存明文密码/
  /// 私钥**（它们在 Preferences 单独 base64 落库）；本地来源恒 NULL（iOS 例外：
  /// 存 `iosBookmark` 安全作用域书签）。
  TextColumn get configJson => text().nullable()();

  /// 截图「媒体数」：上次扫描产出的条目数。
  IntColumn get mediaCount => integer().withDefault(const Constant(0))();

  /// 截图「上次扫描时间」。
  DateTimeColumn get lastScannedAt => dateTime().nullable()();

  /// 上次扫描失败原因（成功则 NULL）。
  TextColumn get lastScanError => text().nullable()();

  /// 是否递归扫描子目录。
  BoolColumn get recursive => boolean().withDefault(const Constant(true))();

  /// 视频分组方式（schema v98）：'series' 按作品识别，'folder' 按导入目录合集。
  /// 与网络连接参数独立；旧来源保持作品识别行为。
  TextColumn get videoGroupingMode =>
      text().withDefault(const Constant('series'))();

  /// 隐私来源（schema v140，反馈 kEAgATi1LF）：true = 本扫描根产出的条目一律按
  /// 「私密」处理（口径同作品级 `media_privacy_flags`，见 fushi_engine
  /// `MediaPrivacySnapshot`）——不上传排行榜公开书架 / 主页、不推 Bangumi。
  /// 设备本地配置（不进互联同步）；存量来源 false。移除隐私来源时条目改由
  /// **会同步**的作品级 `media_privacy_flags` 承载私密（有意为之，理由见
  /// `deleteMediaSource`）。
  BoolColumn get isPrivate => boolean().withDefault(const Constant(false))();

  /// 自动扫描（schema v157，拍板台 C_8oheua0H / ICOLa6LZLU / enSm2GOuFA）：true =
  /// app 启动与回到前台时，这个来源按节流间隔自动重扫一次（调度见 fushi
  /// `source_auto_scan.dart`），扫完照手动「重新扫描」的收尾走（视频来源串联
  /// 「扫描后自动刮削」）。设备本地配置（来源只存在于本机，不进互联同步）；
  /// 默认 false，存量来源 false。
  BoolColumn get autoScan => boolean().withDefault(const Constant(false))();

  /// 列表排序权重（同 [BookTags].sortOrder 范式）。
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();

  /// 创建时间（毫秒戳，同 [EpubBooks].importedAt int 范式）。
  IntColumn get createdAt => integer()();

  /// 自动登记它的视频来源（schema v145，反馈 QAondMh4M5）：视频来源扫到的纯音频目录由
  /// 音乐库登记成音乐来源时记下归属（`music_audio_intake.dart`）。NULL = 用户手动添加。
  /// 删除 owner 时由 `removeSourceLibrary` 先连带移除它自动添加的音乐来源；外键
  /// setNull 只是兜底（owner 行被别的路径删掉时，自动来源退化成手动来源，不连坐删曲目）。
  IntColumn get autoOwnerSourceId => integer().nullable().references(
    MediaSources,
    #id,
    onDelete: KeyAction.setNull,
  )();

  /// 扫描轮次（v183，E3）：每轮扫描 +1，`source_entries.last_seen_scan_id` 小于它的行在
  /// 一轮结束后置 `missing`。
  IntColumn get lastScanId => integer().withDefault(const Constant(0))();
}

/// 用户在音乐来源页单独删掉的自动来源（schema v145）：之后再扫 owner 视频来源时不再把
/// 这个目录登记回来。用户手动重新添加同一目录即解除（行被删）。owner 删除时随外键
/// cascade 清掉。[rootPath] 是 `normalizeSourceRootPath` 归一后的音乐来源根。
@DataClassName('MusicAutoSourceDismissalRow')
class MusicAutoSourceDismissals extends Table {
  IntColumn get ownerSourceId =>
      integer().references(MediaSources, #id, onDelete: KeyAction.cascade)();
  TextColumn get rootPath => text()();
  IntColumn get dismissedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{ownerSourceId, rootPath};
}

// ── series ───────────────────────────────────
// TODO-616 A 合集/系列：把多本独立书 / 多个视频条目折叠成一张「系列卡片」。
// 仿 [MediaSources] 范式（自增 id + sortOrder + createdAt int 毫秒戳）。
@DataClassName('SeriesRow')
class Series extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// 系列名（必填）。
  TextColumn get name => text()();

  /// 系列封面来源：NULL = 自动取系列内 sortOrder 最小成员封面（拍板「首卷自动」）；
  /// 非空 = 手动指定（预留，本期恒 NULL）。不存首卷 entryKey 快照——首卷随增删 / 重排
  /// 变化，渲染时纯函数推导。
  TextColumn get coverSource => text().nullable()();

  /// 系列卡片之间的排序权重（同 [MediaSources].sortOrder 范式）。
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();

  /// 创建时间（毫秒戳，同 [EpubBooks].importedAt int 范式）。
  IntColumn get createdAt => integer()();
}

// ── shelf_entries ───────────────────────────────
// TODO-616 B 排序 + A 归属：以 (mediaType, entryKey) 为稳定身份统管本地 + 远端条目
// 的自定义排序权重与系列归属。三大媒体表不加 seriesId/sortOrder 列（避免双真相源）；
// 远端-only 条目无本地 row 可挂列，故用独立映射表。
@DataClassName('ShelfEntryRow')
class ShelfEntries extends Table {
  /// 媒体种类：'epub' | 'srt' | 'video'（'game' 不写本表——游戏库排序走
  /// `galgame_library_query.dart` 的视图偏好，合集归属见 [MediaCollectionItems]）。
  TextColumn get mediaType => text()();

  /// 条目稳定身份（v83 起 epub 域 = epub_books.uid,导入时刻定死、改标题不再
  /// 漂移,旧的下载后改键迁移已删）：本地 = epubUid / srtUid / videoBookUid；
  /// 远端 = 对端 bookKey（照抄透传,本地无行）/ video.id。**逻辑外键**（不对
  /// 本地三表加 FK：远端 entryKey 无本地表行，写 FK 会在插远端归属时违反
  /// 约束）。孤儿由删除路径主动清理 + 读取期过滤兜底。
  TextColumn get entryKey => text()();

  /// 自定义排序权重（拖拽回写）。无行的旧条目退化为 importedAt 倒序（向后兼容）。
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();

  /// 归属系列（NULL = 散书）。onDelete:setNull 仿 [EpubBooks].sourceId：移除系列时
  /// 成员归 NULL（散回书架），不连坐删条目。
  IntColumn get seriesId => integer().nullable().references(
    Series,
    #id,
    onDelete: KeyAction.setNull,
  )();

  /// 复合主键：一条目一行。
  @override
  Set<Column> get primaryKey => {mediaType, entryKey};
}

// ── media_collections (统一合集：Jellyfin BoxSet/Playlist 式容器) ──────
// 取代旧 [Series] + [ShelfEntries.seriesId]（两者自 v38 起冻结为遗留残留，勿再读写
// 系列语义；[ShelfEntries.sortOrder] 书架排序职责保留）。collection = 无序跨媒体合集
// （展示时按成员 sortIndex → importedAt 排序）；playlist = 有序播放列表（sortIndex 即
// 播放序，点任一成员从该处连播）。删容器 cascade 只删成员引用 [MediaCollectionItems]，
// 绝不删条目本身（Jellyfin「删 BoxSet 不删 LinkedChild」语义）。
@DataClassName('MediaCollectionRow')
class MediaCollections extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// 目录自动合集的本机目录身份（schema v98）；NULL 表示非目录自动合集。
  /// 与来源根一样属于用户外部路径，不跨端同步，不据合集名称推断归属。
  TextColumn get sourceFolderPath =>
      text().nullable().map(const StoredPathConverter())();

  /// 合集名（必填）。
  TextColumn get name => text()();

  /// 'collection' | 'playlist'。
  TextColumn get collectionType =>
      text().withDefault(const Constant('collection'))();

  /// 自定义封面成员 `'<mediaType>|<entryKey>'`；NULL = 自动（playlist 取前 4 成员封面
  /// 2×2 拼贴；collection 取首成员封面堆叠）。不存快照——成员增删/重排后渲染时纯函数推导。
  TextColumn get coverSource => text().nullable()();

  /// **合集自己的**封面图绝对路径（schema v61，BUG-1211）。与 [coverSource] 正交：
  /// 后者是「借哪个成员的封面」，本列是「合集自有一张图」，落在
  /// `<documents>/video_covers/collections/<id>.jpg`（[AppPaths.videoCoversDirectory]
  /// 的子目录 —— 与成员封面同池不同目录，文件名不可能与 `videoCoverFileName(bookUid)`
  /// 撞车）。
  ///
  /// 存在的理由：合集卡封面原先只能「遍历成员借第一张」，于是「给合集换封面」被迫
  /// 退化成「把同一张封面写进每一集」；用户明确否决该语义（BUG-1211：「匹配的是合集
  /// 的封面，谁说应用到本机里面的视频了」）。有了自有列，换合集封面就是改这一列，
  /// 一个成员都不动。
  ///
  /// 无损迁移：nullable 无 default → 旧库既有行全 NULL；渲染端 NULL 时**继续**走原来
  /// 的成员借用链（首个有本地封面的成员 → 远端成员 → 占位），老合集封面逐像素不变
  /// （Never break userspace）。
  ///
  /// 机器本地绝对路径：随数据根迁移改写（`data_root_migrator.dart`，与
  /// [VideoBooks].coverPath / [Galgames].coverPath 同型），且**不跨端同步**。
  TextColumn get coverPath =>
      text().nullable().map(const StoredPathConverter())();

  /// 合集卡自身在库网格中的排序权重（与散条目同层混排，语义同旧 [Series.sortOrder]）。
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();

  /// 创建时间（毫秒戳，同 [EpubBooks].importedAt int 范式）。
  IntColumn get createdAt => integer()();

  /// 合集内手动序（成员 sortIndex）最后一次人为改动的毫秒戳（schema v40，多端库
  /// 联合视图 §2.3）。仅 [FushiDatabase.reorderCollectionItems]（用户拖拽落盘）
  /// bump 为 now；同步应用对端顺序时**镜像对端时间戳而非 now**（否则同步会伪装成
  /// 更新的人为改序，两端时间戳互相追赶）。跨端手动序整合集 LWW 的比较键：新者
  /// 整表覆盖成员 sortIndex。默认 0 = 从未手动排序，任何真实改序都能盖过它。
  IntColumn get orderUpdatedAt => integer().withDefault(const Constant(0))();

  /// 该合集绑定的 AniList 系列 id（schema v45，字幕批量下载用）。用户在合集里确认过
  /// 一次正确的番后快照下来，后续「为整个合集获取字幕」直接按此 id 搜 Jimaku，跳过逐集
  /// 番名猜测。NULL = 未绑定（回退用合集名经 AniList 现解析）。无损迁移：nullable 无
  /// default，旧库既有行全 NULL = 行为与旧版一致。
  IntColumn get anilistId => integer().nullable()();

  /// 系列级音轨偏好（libmpv `AudioTrack.id`，schema v52）。统一合集迁移前多集视频
  /// 共享一行 [VideoBooks]，天然「整片一个音轨」；迁移后每集是独立行、换集不再共享 →
  /// 同系列音轨记忆退化（回归）。把偏好提升回系列容器修根：合集内任一集选音轨即写这里，
  /// 任一集加载优先读这里（回退各集自己行的 `video_playback_settings.audio_track_id`，兼容迁移前已存的
  /// per-book 值）。NULL = 系列内没人选过（回退 per-book / libmpv 默认）。无损迁移：
  /// nullable 无 default → 旧库既有行全 NULL = 行为与旧版一致（Never break userspace）。
  TextColumn get audioTrackId => text().nullable()();

  /// 系列级字幕调轴（音画延迟，毫秒，schema v52）。与 [audioTrackId] 同款「系列共享」
  /// 语义，恢复统一合集迁移前多集共享一个调轴值的行为。合集内任一集调轴即写这里，任一集
  /// 加载优先读这里（回退各集自己的 `video_playback_settings.delay_ms`）。**nullable**（区别于
  /// 逐条值 NULL 时按 0）：NULL = 系列内没人调过（回退 per-book / 0），
  /// 与「显式调成 0」区分，避免 0 哨兵歧义。无损迁移：nullable 无 default → 旧库既有行全
  /// NULL = 行为与旧版一致（Never break userspace）。
  IntColumn get subtitleDelayMs => integer().nullable()();

  /// 系列级**副字幕**独立调轴（毫秒，schema v86，TODO-2837）。与 [subtitleDelayMs]
  /// 同款「系列共享」语义：合集内任一集调副轨轴即写这里，任一集加载优先读这里
  /// （回退各集自己行的 `video_playback_settings.secondary_delay_ms`）。两层都 NULL = 副字幕跟随
  /// 主字幕调轴（v86 前行为）。无损迁移：nullable 无 default → 旧库既有行全 NULL =
  /// 行为与旧版一致（Never break userspace）。
  IntColumn get secondarySubtitleDelayMs => integer().nullable()();

  /// 系列级默认字幕语言代码（`ja` / `en` …，schema v91）。与 [subtitleDelayMs]
  /// 同款「系列共享、nullable」语义：非 NULL 时覆盖合集内每一集的字幕语言选择。
  /// **NULL = 没人配过 → 消费方回退视频内容语言链（`resolveContentLanguage`），
  /// 绝不是 ja**——语言未知不许替用户猜。无损迁移：nullable 无 default → 旧库既有
  /// 行全 NULL = 行为与旧版一致（Never break userspace）。
  TextColumn get subtitleLanguage => text().nullable()();

  /// 系列级偏好的字幕版本组键（schema v91）。值是
  /// `subtitle_version_groups.dart` 的分组键（一个字符串），合集内多版本字幕
  /// （不同字幕组/发布版本）时优先选这一组。与 [subtitleLanguage] 同款语义：
  /// **NULL = 没人配过**（消费方走默认选轨），非 NULL 覆盖每集。无损迁移：
  /// nullable 无 default → 旧库既有行全 NULL = 行为与旧版一致。
  TextColumn get subtitleReleaseGroup => text().nullable()();

  /// 整部作品的默认内容语言（BCP-47，schema v189，反馈 b-dEyxLcFh）。成员没有自己的
  /// 内容语言（`EpubBooks` / `SrtBooks` / `VideoBooks` 的 `language` 为空）时继承它，
  /// 读取一律经 [WorkContentLanguages]，不往成员行里写。NULL = 没设。
  ///
  /// 与 [subtitleLanguage] 是两回事：那个是「要什么语言的字幕」，这个是「内容本身是
  /// 什么语言」（字体链、查词、配置方案语言绑定）。
  TextColumn get contentLanguage => text().nullable()();

  /// [contentLanguage] 最后一次改动的毫秒戳（清除也算改动；NULL = 从没设过）。随合集
  /// 清单跨端同步的 LWW 比较键；同步应用镜像对端的戳，不写 now。
  IntColumn get contentLanguageUpdatedAt => integer().nullable()();

  /// 合集由谁建 / 归谁管（schema v124，AI 整理库 spec
  /// `docs/specs/2026-10-20-ai-library-organize-design.md` §5.1）：
  /// `user`（用户或其它非整理器路径建的；整理器 / 导入器要移出它的成员或把它并掉时
  /// 只记待确认建议，用户同意才执行，2026-11-24 拍板）/ `rule`（规则归组器）/
  /// `ai`（AI 整理）/ `folder`（目录自动合集）。**只升不降**：`ai` / `rule` 合集一旦
  /// 被用户编辑（加减成员、改名、手动排序、合并）就转成 `user`，跨端同步按秩取大
  /// （[collectionOriginRank]），所以转过的永远转不回来。迁移时存量行一律 `user`、
  /// `sourceFolderPath` 非空的回填 `folder`——分不清的宁可当用户的。
  TextColumn get origin => text().withDefault(const Constant('user'))();

  /// 整理分组身份键（schema v124，spec §6）：同一个系列在每台设备上算出同一个键
  /// （外部 id 键 `anilist:` / `tmdb:` / `vndb:`，否则原语言标题归一化键 `t:`）。
  /// 整理收敛（`organize_convergence.dart`）按它把各端各自建的同系列合集认成一个。
  /// NULL = 不是整理器建的、也没从整理合集转来。
  TextColumn get organizeKey => text().nullable()();

  /// 本合集吸收过的其它分组键（schema v124，spec §8.3）：换行分隔、字典序、去重。
  /// 只增不删（跨端按并集合并）：合并掉的合集即使被旧对端复活，它的键也仍指向本合集，
  /// 下一轮收敛照样并回来。空串 = 没吸收过。
  TextColumn get organizeAliases => text().withDefault(const Constant(''))();
}

// ── media_collection_items (合集成员引用 = Jellyfin LinkedChildren) ────
// 复合主键 (collectionId, mediaType, entryKey) 按合集去重：**同一条目可属于多个
// 合集**；删合集 cascade 只删本表引用行。entryKey 是逻辑外键（epub=bookKey / srt=uid /
// video=bookUid / game=galgames.id），不加本地媒体表 DB FK——与 [ShelfEntries].entryKey
// 同理由（远端条目无本地行，写 FK 会违反约束）。孤儿由删除路径主动清理 + 读取期过滤兜底。
/// 主键以合集打头，按条目反查它在哪些合集走 `idx_media_collection_items_entry`（v191）。
@DataClassName('MediaCollectionItemRow')
@TableIndex(
  name: 'idx_media_collection_items_entry',
  columns: {#entryKey, #mediaType},
)
class MediaCollectionItems extends Table {
  /// 所属合集（[MediaCollections].id）。onDelete:cascade = 删合集连带删本引用行。
  IntColumn get collectionId => integer().references(
    MediaCollections,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// 媒体种类：'epub' | 'srt' | 'video' | 'game'（前三者同 [ShelfEntries].mediaType
  /// 值域；'game' 仅存在于本表——游戏库无书架排序行）。自由 TextColumn，无 CHECK。
  TextColumn get mediaType => text()();

  /// 条目稳定身份：epub=bookKey / srt=uid / video=bookUid / game=galgames.id
  /// （game 的 id 是添加时刻微秒时间戳字符串，**本机局域身份**：跨端同步时经
  /// `GameIdentityIndex` 换成外部 id / exe 路径 / 标题等跨端身份，对端解析不到
  /// 本机游戏则透传保存、静默不渲染）。
  TextColumn get entryKey => text()();

  /// 合集内序：playlist 的播放顺序 / collection 的展示顺序。
  IntColumn get sortIndex => integer().withDefault(const Constant(0))();

  /// v159：用户亲手放进这个合集（手动加入 / 撤销 AI 的移出）。为 true 时自动路径
  /// （AI 整理）不得把它移出——「用户否决过移出」记在成员行上、随合集清单同步，
  /// 换一台设备也成立。单调：自动入口只在新插入时写 false，不把 true 改回 false；
  /// 跨端合并取或。见 AI 库管家设计稿 §7。
  BoolColumn get pinnedByUser => boolean().withDefault(const Constant(false))();

  /// 复合主键：同一合集内一条目一行（允许跨合集重复）。
  @override
  Set<Column> get primaryKey => {collectionId, mediaType, entryKey};
}

// ── collection_member_tombstones (合集成员移出/合集删除墓碑) ──────────
// schema v40（多端库联合视图 §2.3）：合集是跨端并集同步（成员 UNION），没有墓碑则
// A 端移出的成员会被 B 端并集复活——与书删除墓碑（[BookTombstones]）同一律。键用
// 合集**自然键 (collectionName, collectionType)** 而非自增 collection_id：两端 id
// 必冲突且无跨端意义（同 backup_merge_engine 的自然键对齐语义），且墓碑必须在
// 合集行被删（移空自删/显式删除）后继续存活。
//
// 两种行共用一张表（spec §2.3「合集级墓碑用同表哨兵」）：
//  - 成员移出墓碑：mediaType/entryKey = 真实成员键，deletedAt = 移出毫秒戳；
//  - 合集删除墓碑：mediaType = entryKey = ''（空哨兵，真实成员键恒非空，无歧义），
//    deletedAt = 删除毫秒戳。
//
// 主键不含 deletedAt（spec 原文把该时间戳列进复合键，但同一成员保留多条移出
// 事件对「防复活 + 重加清墓碑」毫无增益——同步只比较最新一条，重加要清的也是全部；
// 范式仿 [BookTombstones] 单行 LWW：重复移出 upsert 刷新 deletedAt）。
// v57 前列名 removed_at；v57 统一为 deleted_at（与 [BookTombstones] 等墓碑表对齐；
// sync 清单 wire JSON 的 `removedAt` 键是冻结的 wire 契约，与本列名解耦）。
// 重新加入清同键墓碑（[FushiDatabase.addToCollection]）；重建同名合集清合集级
// 墓碑（[FushiDatabase.createMediaCollection]），同插书清书墓碑一律。
@DataClassName('CollectionMemberTombstoneRow')
class CollectionMemberTombstones extends Table {
  /// 合集自然键：名字。
  TextColumn get collectionName => text()();

  /// 合集自然键：'collection' | 'playlist'（同 [MediaCollections].collectionType）。
  TextColumn get collectionType => text()();

  /// 成员媒体种类（'epub' | 'srt' | 'video'）；'' = 合集级删除墓碑哨兵。
  TextColumn get mediaType => text()();

  /// 成员稳定身份（同 [MediaCollectionItems].entryKey）；'' = 合集级删除墓碑哨兵。
  TextColumn get entryKey => text()();

  /// 移出/删除毫秒戳（LWW 比较键；重复移出 upsert 取新）。
  IntColumn get deletedAt => integer()();

  /// 合集级删除哨兵行（mediaType = entryKey = ''）上被删合集的整理分组键**集合**（schema
  /// v124，spec §5.2）：主键 + 吸收过的别名，换行分隔（`encodeOrganizeAliases`）。用户删的
  /// （[organizeMerged] = false）且键不在任何活合集的 [MediaCollections.organizeKey] /
  /// [MediaCollections.organizeAliases] 里 = 用户**拒绝**了这个分组，任何设备上的 AI 都
  /// 不再建它。自动路径删的合集不记键。成员墓碑行恒 NULL。
  TextColumn get organizeKey => text().nullable()();

  /// 合集级删除哨兵行：这次删除是整理器把它**并进了别的合集**（true），还是用户删的
  /// （false，默认）。只看键找不找得到吸收者分不清这两者——吸收者可能还没同步过来；
  /// 分不清就会把并掉的当成用户拒绝、把成员丢回散条目（schema v124，spec §8.5）。
  BoolColumn get organizeMerged =>
      boolean().withDefault(const Constant(false))();

  /// 这条墓碑知识**进入本库**的毫秒戳（schema v128，BUG-3743 后续）：本机作互联 host 时
  /// 清单里的 `publishedAt`（成员墓碑）/ `deletedPublishedAt`（合集级哨兵行），对端用
  /// 「自己的基线 vs 它」判墓碑是不是新闻。只由同步应用端
  /// （`applyCollectionLocalChanges`）给**新知识**盖戳，已有同键同 [deletedAt] 的行原值
  /// 保留、一经确定不刷新。NULL = 本机用户亲手移出 / 删除（进库时刻就是 [deletedAt]，
  /// 对端回退它判）或升级前的存量行。本机自己同步时不读它（本端侧按 [deletedAt] 裁决）。
  IntColumn get publishedAt => integer().nullable()();

  /// 合集级删除哨兵行：这次删除是存量清理（`pruneUnusedRemoteSeriesCollections`）删的
  /// 「没人动过的媒体服务器剧名合集」（true），不是用户删的（false，默认）。schema
  /// v186（BUG-5601）。视频库的剧名临时分组只被用户删除挡下，自动清理的不挡——清理
  /// 不改变显示；合集同步里它输给成员带 pinned 的活合集（别的设备上用户认领过）。成员
  /// 墓碑行恒 false。
  BoolColumn get autoPruned => boolean().withDefault(const Constant(false))();

  /// 一 (合集, 成员) 一行；合集级哨兵行天然也唯一。
  @override
  Set<Column> get primaryKey => {
    collectionName,
    collectionType,
    mediaType,
    entryKey,
  };
}

// ── fushi_paired_peers ─────────────────────────────
// TODO-1017 阶段1：互联（Fushi server 局域网配对）的 per-peer 授权凭据表。每个
// 已配对设备一行，token 是该设备访问本机 Fushi server 的长期凭据。范式仿
// [MediaSources]（自增 id + text().unique() 身份列 + int 毫秒戳时间列）。
// SQL 表名走 drift 默认 snake_case（fushi_paired_peers）；旧名 hibiki_paired_peers
// 由 v69 迁移一次性 ALTER TABLE RENAME（终局清算：运行时/持久化零旧名，旧名只
// 允许活在迁移步里）。
@DataClassName('FushiPairedPeerRow')
class FushiPairedPeers extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// 对端设备的稳定身份（配对握手时对端上报的 device/installation id）。
  /// UNIQUE：一设备一行，[upsertPairedPeer] 靠它 insertOnConflictUpdate 幂等。
  TextColumn get peerId => text().unique()();

  /// 对端设备显示名（配对时上报，可为空）。
  TextColumn get deviceName => text().nullable()();

  /// 🔴 凭据红线：本列为敏感授权凭据，**当前明文列存**（与既有 MediaSources
  /// 密码引用「密码存储方案待定」的现状一致——per-peer token 加密方案同为后续
  /// 决策点，本阶段先落地表结构）。绝不写日志、绝不进 sync/backup 明文导出。
  TextColumn get token => text()();

  /// 配对时间（毫秒戳，同 [Series].createdAt / [MediaSources].createdAt int 范式）。
  IntColumn get pairedAtMs => integer()();

  /// 对端上次访问时的来源 IP（诊断/展示用，可为空）。
  TextColumn get lastSeenIp => text().nullable()();
}

// ── book_tombstones ─────────────────────────────────────────────────
// TODO-1195 part B：已删书墓碑。用户从书架删除一本书时记一条 book_key（+删除时刻），
// 供备份「合并导入」跳过——避免把用户已删的书从旧备份里复活（reported bug：导入备份出现
// 不该有的书）。重新导入/新增同 book_key 的书会清除其墓碑（见 [insertEpubBook]）。仅
// 合并导入消费；覆盖导入是整库替换（用户明确选择用备份替换），故不看墓碑（Never break
// userspace：覆盖语义不变）。范式仿 [BookProfiles]（text book_key 主键 + int 毫秒戳）。
@DataClassName('BookTombstoneRow')
class BookTombstones extends Table {
  TextColumn get bookKey => text()();
  IntColumn get deletedAt => integer()();

  @override
  Set<Column> get primaryKey => {bookKey};
}

// ── statistics_tombstones ───────────────────────────────────────────
// TODO-1204 后续：per-book/video 统计删除墓碑。用户在统计页长按某本书/视频那一行
// 确认「删除该项统计」时，记一条 (title, sourceType) 墓碑（+删除时刻）。统计聚合表
// （reading_statistics / video_watch_statistics / lookup_mining_counters）都按
// title 聚合、跨设备/备份走 MAX-union 只增不减，若只本地删行、下次云同步 / 备份合并
// 会把 peer 快照里的旧数字加回来（复活）。墓碑让 aggregate_sync 的
// applySnapshotToLocal 与 backup_merge_engine 的 MAX-union INSERT 跳过被删的
// (title, sourceType)，删掉的书统计不复活。用户又读该书 / 查词（addReadingStatistic
// / addVideoWatchStatistic / addLookupCount / addMineCountPerBook 新建当日行）会清
// 除其墓碑，让该书统计重新生效（范式仿 [BookTombstones] 的插书清墓碑）。sourceType
// 与统计来源同值（'book' | 'video'）——同名书与视频各自独立立碑 / 清碑。
@DataClassName('StatisticsTombstoneRow')
class StatisticsTombstones extends Table {
  TextColumn get title => text()();
  TextColumn get sourceType => text()(); // 'book' | 'video'
  IntColumn get deletedAt => integer()();

  @override
  Set<Column> get primaryKey => {title, sourceType};
}

// ── book_tag_membership_tombstones ──────────────────────────────────
// tags 稳健档跨端同步（LWW-element-set）：用户从一本书/视频移除某标签时记一条
// (itemKey, mediaType, tagName) 墓碑（+移除时刻 deletedAt）。sync 合并按名把两端
// 当前标签并集，再用「该标签的最大 addedAt vs 最大 deletedAt」逐名裁决 add-wins/
// remove-wins——避免「A 移除标签 → B 没移除 → B 下轮把标签又并回 A」的复活，也避免
// 误删并发新增。重新给同一 (itemKey, tagName) 加标签会清除其墓碑（[addTagToBook]/
// [addTagToVideoBook]/[setTagsForBook]/[setTagsForVideoBook] 内清碑），让重加生效。
// 范式仿 [CollectionMemberTombstones]（自然键 + 单行 LWW deletedAt，重加清碑）。
// v57 前列名 removed_at；v57 统一为 deleted_at（与其余墓碑表对齐）。
@DataClassName('BookTagMembershipTombstoneRow')
class BookTagMembershipTombstones extends Table {
  /// 被移除标签的宿主稳定身份：EPUB 的 bookKey / 视频的 bookUid（跨设备一致）。
  TextColumn get itemKey => text()();

  /// 宿主媒体种类：'epub' | 'video'（同名书与视频各自独立立碑/清碑）。
  TextColumn get mediaType => text()();

  /// 被移除的标签名（标签跨设备身份 = name，与 [getOrCreateTagByName] 同语义）。
  TextColumn get tagName => text()();

  /// 移除毫秒戳（LWW 比较键；重复移除 upsert 取新）。
  IntColumn get deletedAt => integer()();

  @override
  Set<Column> get primaryKey => {itemKey, mediaType, tagName};
}

// ── book_custom_css ─────────────────────────────────────────────────
// per-book 自定义 CSS 跨端同步的时间戳载体。磁盘真相源是 extractDir 里被改写的 .css
// 文件（+ `.original` 备份，见 BookCssRepository），但磁盘无跨设备可比较的版本；本表按
// (bookKey, relativePath) 记录用户自定义的 CSS 文本 + updatedAt，让 sync 走 LWW（按
// updatedAt 取较新，整块文本不能并集）。[deleted]=true 表「已重置回原始」的墓碑（updatedAt
// 记重置时刻），使「reset」也能跨端传播（否则删行无法与「从未自定义」区分）。空表 =
// 从未自定义 = sync 零命中（Never break userspace）。范式仿 [BookProfiles]（text 复合键 +
// int 毫秒戳）。
@DataClassName('BookCustomCssRow')
class BookCustomCss extends Table {
  /// 书稳定身份（v82 起 = EpubBooks.uid，本机稳定；跨设备/备份合并经
  /// epub_books 双侧 JOIN 换键）。删书清理走 deleteEpubBook 显式级联。
  TextColumn get bookUid => text()();

  /// 书内 CSS 文件相对路径（extractDir 内，正斜杠归一，同 [CssFileEntry].relativePath）。
  TextColumn get relativePath => text()();

  /// 用户自定义的 CSS 全文（[deleted]=true 时无意义，留空）。
  TextColumn get content => text().withDefault(const Constant(''))();

  /// true = 已重置回原始（重置墓碑）；false = 有自定义内容。
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();

  /// 最后修改毫秒戳（LWW 比较键；保存/重置都刷新）。
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => {bookUid, relativePath};
}

// ── sync_deletion_tombstones ────────────────────────────────────────
// 显式确认式删除传播的墓碑：本地删除一个资产（书/有声书/视频/本地音频）时记一条
// (mediaType, itemKey, deletedAt)。同步时把墓碑发布到远端（云 __tombstones__ 标记 /
// 互联 host DELETE），并让 compare 对话框据此双向弹确认（「远端已删 X，本地也删？」/
// 「你删了 X，远端也删？」）。绝不静默自动删（与 union-only 的安全取舍一致，见
// sync_orchestrator「Deletes are never propagated」）。重新导入/新增同 (mediaType,
// itemKey) 清除其墓碑（防「删了又加、墓碑还在」的误删）。范式仿 [BookTombstones]。
// 与 backup 专用的 [BookTombstones]（只 bookKey+deletedAt、供合并导入防复活）区分：本表
// 是 sync 通道专用、跨资产统一、带 remotePublishedAt 发布状态。
@DataClassName('SyncDeletionTombstoneRow')
class SyncDeletionTombstones extends Table {
  /// 资产种类：'book' | 'audiobook' | 'video' | 'localaudio'。
  TextColumn get mediaType => text()();

  /// 资产跨设备稳定身份：book=bookKey / audiobook=bookKey / video=bookUid /
  /// localaudio=displayName。
  TextColumn get itemKey => text()();

  /// 本地删除毫秒戳。
  IntColumn get deletedAt => integer()();

  /// 已发布到远端的毫秒戳（0 = 尚未发布；发布后置为发布时刻，避免每轮重发）。
  IntColumn get remotePublishedAt => integer().withDefault(const Constant(0))();

  /// v142：这本书在云盘同步根下的书文件夹名（仅 book 墓碑；删除时按**当时的书名**记下
  /// `sanitizeTtuFilename(title)`，与 `SyncBackend.ensureBookFolder` 建文件夹同一派生）。
  /// 墓碑键是 bookKey / 对端键，不一定等于文件夹名，所以删云盘文件夹只认这一列。
  /// null = 不知道（v142 之前写的墓碑、非书资产、删除时拿不到书名）——这种墓碑云通道
  /// 不删任何文件夹。
  TextColumn get cloudFolderName => text().nullable()();

  /// v142：云盘书文件夹的处置结论（[TombstoneCloudFolderState.dbValue]）：0 = 未处置
  /// （含 v142 之前的全部墓碑），1 = 已删掉，2 = 发布时核实云盘上本就没有。云盘书库的
  /// 远端占位卡只对 1 / 2 停止隐藏——那之后同名文件夹只可能是删除之后重新上传的新书。
  IntColumn get cloudFolderState => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {mediaType, itemKey};
}

// ── revealed_images ─────────────────────────────────────────────────
// 图片防剧透遮罩「已揭开」状态的持久真相源。per-(bookKey, imageKey)：imageKey =
// extractDir 相对、解码、正斜杠归一的图片路径（如 `OEBPS/images/foo.jpg`）。阅读器
// WebView（JS __fushiImageRevealKey）与图片库 IllustrationsViewerPage（File 相对路径）
// 都归一到这同一个 key，实现「书内揭开↔图片库揭开」双向同步（同一张图只存一行）。
// 揭开即 insertOnConflictUpdate 一行（幂等）；空表 = 全部保持遮罩（旧库升级后行为与旧版
// 完全一致，Never break userspace）。删书经 EpubBooks FK cascade 连带清本表。范式仿
// [BookCustomCss]（text 复合键 + int 毫秒戳，为将来 sync/backup 留 LWW 口）。
@DataClassName('RevealedImageRow')
class RevealedImages extends Table {
  /// 书稳定身份（v82 起 = EpubBooks.uid）。无 SQL FK（uid 唯一性是 partial
  /// 索引），删书清理走 deleteEpubBook 显式级联，守卫测试兜底。
  TextColumn get bookUid => text()();

  /// 图片稳定 key（extractDir 相对、解码、正斜杠路径，如 `OEBPS/images/foo.jpg`）。
  TextColumn get imageKey => text()();

  /// 揭开毫秒戳（LWW 比较键；备份合并取较新）。
  IntColumn get revealedAt => integer()();

  @override
  Set<Column> get primaryKey => {bookUid, imageKey};
}

// ── collection_scrape_meta ──────────────────────────────────────────
// 合集条目刮削元数据（schema v64，BUG-1310）：一个合集一行。
//
// 为什么不是复用 [VideoScrapeMeta]：那张表主键是 bookUid、外键指向 VideoBooks，
// 承载的是**单集**资料。而简介 / 评分 / 放送日期 / 标签本质属于「一部作品」——
// 在统一合集模型里，「一部作品」就是合集，不是它的第 7 集。合集此前没有元数据
// 宿主，于是旧合集封面匹配流程只能下一张海报就结束，
// 用户看到的详情页除了标题和进度什么都没有。
//
// 也不是往 [MediaCollections] 加十来个可空列：与 VideoScrapeMeta 同一条理由——
// 刮削资料是**可重建的缓存**（删了重刮即可），合集主表是用户数据（名字/排序/
// 音轨偏好）。分表让「清空刮削缓存」= 一条 DELETE，且不撑大合集主表行宽。
//
// 删合集经 FK cascade 连带清本表。空表 = 全部未刮削（旧库升级后行为与旧版一致，
// Never break userspace）。
@DataClassName('CollectionScrapeMetaRow')
class CollectionScrapeMeta extends Table {
  /// 合集身份（= MediaCollections.id）。删合集 cascade 清本表。
  IntColumn get collectionId => integer().references(
    MediaCollections,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// 来源（`ScrapeSource.name`：bangumi / tmdb / offlineDb / manualUrl）。
  TextColumn get source => text()();

  /// 源内条目 id（Bangumi subject id / TMDB id），字符串化存储。
  TextColumn get subjectId => text()();

  /// 条目主标题（中文优先）。合集名回写用它，但**本列独立保存**：用户事后手动改
  /// 合集名不该篡改「刮到的条目叫什么」这一事实（重刮判据 / 展示原始条目名要它）。
  TextColumn get title => text()();

  /// 原名（日文原题）；与 [title] 相同或缺失时为 null。
  TextColumn get originalTitle => text().nullable()();

  /// 条目简介（含换行）。
  TextColumn get summary => text().nullable()();

  /// 放送开始日期 `YYYY-MM-DD`。存字符串而非 DateTime：源数据常见只精确到年或
  /// 年月的残缺日期，转 DateTime 会凭空补月/日造假（与 VideoScrapeMeta 同规矩）。
  TextColumn get airDate => text().nullable()();

  /// 评分（0~10）与评分人数。
  RealColumn get rating => real().nullable()();
  IntColumn get ratingCount => integer().nullable()();

  /// 总话数。
  IntColumn get episodeCount => integer().nullable()();

  /// 标签 JSON 数组：`[{"name":"日常","count":1234}]`（按热度降序）。
  TextColumn get tagsJson => text().nullable()();

  /// infobox JSON 数组：`[{"key":"导演","value":"..."}]`（摊平，值为数组时用 `/`
  /// 连接）。存原始 key 名，展示层不翻译。
  TextColumn get infoboxJson => text().nullable()();

  /// **横版背景图**绝对路径（BUG-1298 的数据层根治）。
  ///
  /// 详情页 hero 是约 2.7:1 的宽幅槽，而 [MediaCollections.coverPath] 存的是 2:3
  /// 竖版海报——把海报 cover 进宽槽要放大 4.5 倍、只剩中间 26%。根治办法是让宽槽
  /// 有自己的横版图源：TMDB 的 `backdrop_path` 就在搜索响应里（同一次请求，零额外
  /// 开销）。落在 `video_covers/collections/<id>_backdrop.jpg`。
  ///
  /// NULL = 该源没有横版图（Bangumi 只提供竖版海报，永远为 NULL）。此时 hero 回落
  /// 到海报 + `LandscapeCoverImage` 的模糊垫底——那不是补丁，是 Bangumi 源的常态路径。
  TextColumn get backdropPath =>
      text().nullable().map(const StoredPathConverter())();

  /// 条目详情页 URL，供「查看条目」跳转。
  TextColumn get detailUrl => text().nullable()();

  /// 本行写入时间（重刮判据 / 展示「资料更新于」）。
  DateTimeColumn get scrapedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {collectionId};
}

// ── video_scrape_meta ───────────────────────────────────────────────
// 视频条目刮削元数据（「抄 Bangumi」）：一本视频书一行，存的是**条目级**资料
// （简介/评分/放送/话数/标签/制作人员），不是文件级资料。封面图仍落
// `video_covers/` 文件 + `cover_meta.json`（来源标记），本表只管文字资料，二者
// 按 bookUid 对齐、互不覆盖：封面可以是手动设置的而资料是刮来的。
//
// 为什么单独一张表而不是往 [VideoBooks] 加列：刮削资料是**可重建的缓存**（删了
// 重刮即可），而 VideoBooks 是用户数据（路径/进度/字幕选择）。分表让「清空刮削
// 缓存」= 一条 DELETE，且 VideoBooks 的行宽不被十来个可空列撑大。
//
// 删视频经 FK cascade 连带清本表。空表 = 全部未刮削（旧库升级后行为与旧版一致，
// 自动刮削会逐步回填，Never break userspace）。
@DataClassName('VideoScrapeMetaRow')
class VideoScrapeMeta extends Table {
  /// 视频书稳定身份（= VideoBooks.bookUid）。删视频 cascade 清本表。
  TextColumn get bookUid =>
      text().references(VideoBooks, #bookUid, onDelete: KeyAction.cascade)();

  /// 来源（`ScrapeSource.name`：bangumi / tmdb / offlineDb / manualUrl）。
  TextColumn get source => text()();

  /// 源内条目 id（Bangumi subject id / TMDB id），字符串化存储。
  TextColumn get subjectId => text()();

  /// 条目主标题（中文优先，= Bangumi `name_cn` 非空否则 `name`）。
  TextColumn get title => text()();

  /// 原名（日文原题，= Bangumi `name`）；与 [title] 相同或缺失时为 null。
  TextColumn get originalTitle => text().nullable()();

  /// 条目简介（Bangumi `summary` 原文，含换行）。
  TextColumn get summary => text().nullable()();

  /// 放送开始日期 `YYYY-MM-DD`（Bangumi `date`）。存字符串而非 DateTime：源数据
  /// 常见只精确到年或年月的残缺日期，转 DateTime 会凭空补月/日造假。
  TextColumn get airDate => text().nullable()();

  /// 评分（Bangumi `rating.score`，0~10）。
  RealColumn get rating => real().nullable()();

  /// 评分人数（Bangumi `rating.total`）。
  IntColumn get ratingCount => integer().nullable()();

  /// 总话数（Bangumi `eps` / `total_episodes`）。
  IntColumn get episodeCount => integer().nullable()();

  /// 标签 JSON 数组：`[{"name":"日常","count":1234}]`（Bangumi `tags`，按热度降序）。
  TextColumn get tagsJson => text().nullable()();

  /// infobox JSON 数组：`[{"key":"导演","value":"..."}]`（Bangumi `infobox` 摊平，
  /// 值为数组时用 `/` 连接）。存原始 key 名，展示层不翻译（源就是中文）。
  TextColumn get infoboxJson => text().nullable()();

  /// 条目详情页 URL（`https://bgm.tv/subject/<id>`），供「查看条目」跳转。
  TextColumn get detailUrl => text().nullable()();

  /// 集号（v66 / TODO-2491）：集级刮削按文件名解析的集号与源的分集列表对齐后写入
  /// （TMDB `episode_number` / Bangumi `sort`）。NULL = 本行是旧的**作品级**资料
  /// （v54~v64 的自动刮削把整部作品的简介写进每个文件），或集级刮削未能从文件名
  /// 解出集号。存对齐后的**源侧集号**而非文件名原文，便于重刮时按号更新。
  IntColumn get episodeNumber => integer().nullable()();

  /// 本行写入时间（重刮判据 / 展示「资料更新于」）。
  DateTimeColumn get scrapedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {bookUid};
}

// ── collection_relations ────────────────────────────────────────────
// 合集相关作品（v66 / TODO-2484）：一行 = 「某合集 → 一部相关作品」的有向边，
// 来自刮削源的关联数据（Bangumi subject relations / TMDB tv seasons 与
// movie belongs_to_collection）。目标两态：
//   - 纯刮削：只有 (source, subjectId, title, coverUrl/coverPath)，本地库里还没有
//     对应合集，UI 只能展示 + 跳源详情页；
//   - 已绑定：targetCollectionId 非空，点击可直接跳本地合集。
// 两态不是两张表：绑定只是在纯刮削行上补一个本地 id（「升级绑定」），身份仍由
// (collectionId, source, subjectId) 决定。
//
// 与 [CollectionScrapeMeta] 同族：可重建的刮削缓存（删了重刮即回填），删除合集
// FK cascade 连带清边；目标合集被删则 setNull 退回纯刮削态（刮削事实还在，只是
// 本地绑定失效——这正是「目标两态」的语义，不需要墓碑）。
//
// v162：起点与已绑定目标都可以是**单视频**（挂在单个视频上的作品，散装电影）。
// 起点合集 / 单视频二选一（CHECK，同 [MediaImages] 的单一归属），删视频 cascade
// 清边；已绑定目标合集 / 单视频至多一个，目标视频被删 setNull 退回纯刮削态。
// 存量行（起点都是合集）按列名原样拷贝，新两列为 NULL。
@DataClassName('CollectionRelationRow')
class CollectionRelations extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// 边的起点：本地合集（与 [bookUid] 二选一）。删合集 cascade 清边。
  IntColumn get collectionId => integer().nullable().references(
    MediaCollections,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// 边的起点：单视频（v162，与 [collectionId] 二选一；挂在单个视频上的作品，
  /// 散装电影）。删视频 cascade 清边。
  TextColumn get bookUid => text().nullable().references(
    VideoBooks,
    #bookUid,
    onDelete: KeyAction.cascade,
  )();

  /// 关系类型，wire 值固定小写下划线：`prequel`（前传）/ `sequel`（续集）/
  /// `side_story`（番外/外传）/ `movie`（剧场版）/ `spin_off`（衍生）/ `other`。
  /// 源侧的中文/自由文本关系词在抓取层映射成这六个值再落库，UI 不解析源词。
  TextColumn get relationType => text()();

  /// 同一合集内的展示顺序（抓取层按源返回顺序编号，0-based 致密）。
  IntColumn get sortIndex => integer().withDefault(const Constant(0))();

  /// 已绑定态：目标在本地库中的合集 id。纯刮削态为 NULL；目标合集被删自动
  /// setNull 退回纯刮削态。
  IntColumn get targetCollectionId => integer().nullable().references(
    MediaCollections,
    #id,
    onDelete: KeyAction.setNull,
  )();

  /// 已绑定态（v162）：目标在本地库中是单视频（散装电影）时的 bookUid，与
  /// [targetCollectionId] 至多一个非空。目标视频被删自动 setNull 退回纯刮削态。
  TextColumn get targetBookUid => text().nullable().references(
    VideoBooks,
    #bookUid,
    onDelete: KeyAction.setNull,
  )();

  /// 目标条目来源（`ScrapeSource.name`：bangumi / tmdb）。
  TextColumn get source => text()();

  /// 目标条目在源内的 id（Bangumi subject id / TMDB id 或季 id），字符串化。
  TextColumn get subjectId => text()();

  /// 目标条目标题（源侧中文优先）。
  TextColumn get title => text()();

  /// 目标封面远程 URL（未下载时 UI 可按需拉取）。
  TextColumn get coverUrl => text().nullable()();

  /// 目标封面本地路径（抓取层下载落地后回填）。
  TextColumn get coverPath =>
      text().nullable().map(const StoredPathConverter())();

  /// 起点合集 / 单视频恰好一个；已绑定目标合集 / 单视频至多一个。
  @override
  List<String> get customConstraints => <String>[
    'CHECK ((collection_id IS NULL) != (book_uid IS NULL))',
    'CHECK (target_collection_id IS NULL OR target_book_uid IS NULL)',
  ];

  /// 同一起点下同一源内条目只此一边（重复刮削按此去重）。两条唯一键分别覆盖两种
  /// 起点——SQLite 的 UNIQUE 对 NULL 不判等，各自只约束自己那种起点的行。
  @override
  List<Set<Column>> get uniqueKeys => [
    {collectionId, source, subjectId},
    {bookUid, source, subjectId},
  ];
}

// ── media_images ────────────────────────────────────────────────────
// 媒体附加图组（v68，Jellyfin 图组对齐）：一行 = 一张附加图（横版背景 backdrop /
// 标题 logo / 带字横图 title_card），归属**二选一**——合集（collectionId）或单视频
// （bookUid），CHECK 约束在 DB 层锁死单一归属。主封面**不进本表**：仍是
// `MediaCollections.coverPath` / `VideoBooks.coverPath`（冻结契约，书架/GC/同步
// 全部围绕它）。
//
// 为什么是一张表而不是逐列加（对齐 Jellyfin `ItemImageInfo[]` 扁平数组）：
// backdrop 允许多张（position 排序，详情页 10 秒轮换），列模型装不下；且合集与
// 散装电影两个归属方各拷一套列就是四份特例。只有 backdrop 允许 position>0
// （Jellyfin `AllowsMultipleImages` 同拍板），logo / title_card 每归属一张。
//
// 与 [CollectionScrapeMeta] 同族：可重建的刮削缓存（重刮即回填）。v64 的
// `CollectionScrapeMeta.backdropPath` 由 v68 迁移搬进本表（kind='backdrop',
// position=0），旧列冻结为遗留残留（Series 先例）——读写一律走本表，勿再碰旧列。
// 删合集 / 删视频经 FK cascade 清行；磁盘文件由受管文件账本回收（`path` 带账本声明，
// 删行触发器释放引用，唯一回收器 `ManagedFileKeeper` 删，第 3 批 D3）。
@DataClassName('MediaImageRow')
class MediaImages extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// 归属合集（与 [bookUid] 二选一）。删合集 cascade 清行。
  IntColumn get collectionId => integer().nullable().references(
    MediaCollections,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// 归属单视频（与 [collectionId] 二选一；散装电影的图组）。删视频 cascade 清行。
  TextColumn get bookUid => text().nullable().references(
    VideoBooks,
    #bookUid,
    onDelete: KeyAction.cascade,
  )();

  /// 图种类（`MediaImageKind.dbValue`：backdrop / logo / title_card）。
  TextColumn get kind => text()();

  /// 同归属同种类内的排序位（仅 backdrop 允许 >0；其余恒 0）。
  IntColumn get position => integer().withDefault(const Constant(0))();

  /// 本地文件路径（合集图落 `video_covers/collections/`，视频图落
  /// `video_covers/images/`；受管文件账本登记，见上）。
  TextColumn get path => text().map(const StoredPathConverter())();

  /// 来源远程 URL（重下/诊断用；手动设置的图为 null）。
  TextColumn get sourceUrl => text().nullable()();

  /// v187 段 8 来源锁（与 [ItemImages.userChosen] 同一口径）：用户亲手选的图（视频作品 /
  /// 合集详情页「横幅…」）为 true。刮削整组重写（[FushiDatabase.replaceMediaImagesForCollection]
  /// / [FushiDatabase.replaceMediaImagesForBook]）与全量清理一律跳过这一种图、不删不换；
  /// 用户换图 / 移除照常生效（移除 = 解锁，交还给下一次刮削）。存量行 false = 刮削来源。
  /// 读侧（详情页 hero、系列色块）用户选的那张压过刮削图组与作品图组。
  BoolColumn get userChosen => boolean().withDefault(const Constant(false))();

  /// 单一归属：合集与视频二选一，恰好一个非空。
  @override
  List<String> get customConstraints => <String>[
    'CHECK ((collection_id IS NULL) != (book_uid IS NULL))',
  ];

  /// 同归属同种类同槽位唯一（重复刮削整组替换按此幂等）。两条唯一键分别覆盖两种
  /// 归属——SQLite 的 UNIQUE 对 NULL 不判等，各自只约束自己那种归属的行。
  @override
  List<Set<Column>> get uniqueKeys => [
    {collectionId, kind, position},
    {bookUid, kind, position},
  ];
}

// ── item_scrape_meta / item_images（单本书 / 漫画 / 字幕书 / 游戏的刮削资料，v161）──
// 2026-11-16 所有者：「都接上啊横屏海报都得用」——所有刮削过的条目都要走共享系列
// 色块（竖版海报斜放 + 无字横版背景图 + 概览 / chip），单本书 / 单本漫画 / 单个游戏
// 也不例外。此前只有视频（[VideoScrapeMeta] / [MediaImages] 的 bookUid 归属，FK 指向
// VideoBooks）和合集（[CollectionScrapeMeta] / [MediaImages] 的 collectionId 归属）
// 有刮削宿主，单本书 / 漫画 / 游戏无处可放。
//
// 为什么是新表而不是扩 [MediaImages] / [VideoScrapeMeta]：那两张的归属是**真外键**
// （删宿主 FK cascade），且 media_images 有「collectionId / bookUid 恰好一个」的
// CHECK——SQLite 改 CHECK 要整表重建，再加第三种文本归属会把「真外键 + cascade」
// 的不变量变成「部分行有外键、部分行靠应用清理」。书 / 字幕书 / 游戏三类宿主分在
// 三张表（epub_books.uid / srt_books.uid / galgames.id），本来就挂不了单一外键。
//
// 键与 [MediaCollectionItems] 同一套**逻辑外键**（`MediaKind.dbValue` +
// entryKey：epub=EpubBooks.uid（漫画 / PDF 同为 EpubBooks 行）/ srt=SrtBooks.uid /
// game=Galgames.id）：书架 / 游戏库手里本来就有这组身份（合集成员、拖卡 MediaRef
// 都用它），批量预取后按同一键查，零换算。video 不进本表（视频有自己的规范刮削
// 宿主），写入口拒收。
//
// 与 [CollectionScrapeMeta] 同族：可重建的刮削缓存（删了重刮即回填），空表 = 全部
// 未刮削（旧库升级后行为与旧版一致）。宿主删除没有 DB cascade——删书 / 删字幕书 /
// 删游戏的路径在同一事务里显式清行（与 shelf_entries / 合集成员同一处），图片文件
// 由删除路径按「落在 item_images 目录内」的护栏回收。
@DataClassName('ItemScrapeMetaRow')
class ItemScrapeMeta extends Table {
  /// 宿主种类（`MediaKind.dbValue`：epub / srt / game）。
  TextColumn get mediaType => text()();

  /// 宿主稳定身份（同 [MediaCollectionItems.entryKey] 口径）。
  TextColumn get entryKey => text()();

  /// 来源：书籍刮削源名（`BookScrapeSource.name`：bangumi / dlsite / …）、游戏
  /// 元数据源 key（bgm / vndb / dlsite），脚本 / 手动写入为 `manual`。
  TextColumn get source => text()();

  /// 源内条目 id；手动写入为 null。
  TextColumn get subjectId => text().nullable()();

  /// 条目主标题（中文优先）；只记事实，不回写书名（显示名覆盖另有存储）。
  TextColumn get title => text().nullable()();

  /// 原名；与 [title] 相同或缺失时为 null。
  TextColumn get originalTitle => text().nullable()();

  /// 简介（含换行）。
  TextColumn get summary => text().nullable()();

  /// 出版 / 发行日期 `YYYY-MM-DD`，允许只到年或年月（与 [CollectionScrapeMeta]
  /// 同规矩：不凭空补月日）。
  TextColumn get airDate => text().nullable()();

  /// 评分（0~10）与评分人数。
  RealColumn get rating => real().nullable()();
  IntColumn get ratingCount => integer().nullable()();

  /// 标签 JSON 数组：`[{"name":"日常","count":1234}]`（按热度降序；与
  /// [CollectionScrapeMeta.tagsJson] 同形，展示层共用一个解析函数）。
  TextColumn get tagsJson => text().nullable()();

  /// 条目详情页 URL，供「查看条目」跳转。
  TextColumn get detailUrl => text().nullable()();

  /// 本行写入毫秒戳。
  IntColumn get scrapedAt => integer()();

  /// v177 字段锁（与视频 `video_metadata_works.locked_fields` 同形）：逗号分隔的
  /// 可锁字段名，例如 `summary`。用户手填过的字段进这里，之后条目刮削一律保留
  /// 旧值（BUG-5111）。NULL / 空 = 无锁；值域由引擎 `ItemScrapeLockableField`
  /// 维护，未知值静默忽略（前向兼容）。
  TextColumn get lockedFields => text().nullable()();

  @override
  Set<Column> get primaryKey => {mediaType, entryKey};
}

/// 单本书 / 漫画 / 字幕书 / 游戏的附加图（横版背景 backdrop / 标题 logo），与
/// [ItemScrapeMeta] 同一逻辑外键。语义对齐 [MediaImages]（`kind` =
/// `MediaImageKind.dbValue`，只有 backdrop 允许 position>0），只是归属换成
/// (mediaType, entryKey)。不进本表的：主封面（书的 override 封面 / 游戏
/// `galgames.cover_path` 照旧）。文件落 `<documents>/video_covers/items/`
/// （`VideoStorage.itemImagesDir`，与合集 / 单视频附加图同一目录族：数据根迁移、
/// 存储占用统计照常覆盖；文件由受管文件账本回收）。
@DataClassName('ItemImageRow')
class ItemImages extends Table {
  /// 宿主种类（`MediaKind.dbValue`），同 [ItemScrapeMeta.mediaType]。
  TextColumn get mediaType => text()();

  /// 宿主稳定身份，同 [ItemScrapeMeta.entryKey]。
  TextColumn get entryKey => text()();

  /// 图种类（`MediaImageKind.dbValue`：backdrop / logo / title_card）。
  TextColumn get kind => text()();

  /// 同宿主同种类内的排序位（仅 backdrop 允许 >0）。
  IntColumn get position => integer().withDefault(const Constant(0))();

  /// 本地文件绝对路径。
  TextColumn get path => text().map(const StoredPathConverter())();

  /// 来源远程 URL（重下 / 诊断用；本地文件写入为 null）。
  TextColumn get sourceUrl => text().nullable()();

  /// v187 段 8 来源锁：用户亲手选的图（书详情页「横幅…」、AI / 控制通道的明确写入）为
  /// true，刮削写入（元数据刮削写回、卷封面横幅、游戏刮削）一律跳过这一组，不覆盖；
  /// 用户换图 / 移除照常生效（移除 = 解锁，交还给下一次刮削）。存量行 false = 刮削
  /// 来源。判据与写入口只在引擎 `ItemScrapeStore`。
  BoolColumn get userChosen => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {mediaType, entryKey, kind, position};
}

// ── video_metadata_works（v77：视频规范作品资料）─────────────────────
// MoviePilot 风格来源刮削的规范宿主。一行是一部作品，归属本地合集（电视剧）或
// 独立视频（电影）二选一；旧 CollectionScrapeMeta / VideoScrapeMeta 继续作为兼容
// 投影，避免详情页一次性迁移。整组表均是可重建、本机路径相关缓存，不进入 live-sync。
@DataClassName('VideoMetadataWorkRow')
class VideoMetadataWorks extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// 电视剧作品通常绑定合集；与 [bookUid] 恰好一个非空。
  IntColumn get collectionId => integer().nullable().references(
    MediaCollections,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// 独立电影通常绑定视频；与 [collectionId] 恰好一个非空。
  TextColumn get bookUid => text().nullable().references(
    VideoBooks,
    #bookUid,
    onDelete: KeyAction.cascade,
  )();

  /// `movie` | `tv`。值域由视频刮削域枚举维护，DB 保持前向兼容。
  TextColumn get mediaType => text()();
  TextColumn get title => text()();
  TextColumn get originalTitle => text().nullable()();
  TextColumn get overview => text().nullable()();
  TextColumn get tagline => text().nullable()();
  TextColumn get premiereDate => text().nullable()();
  TextColumn get endDate => text().nullable()();
  IntColumn get year => integer().nullable()();
  RealColumn get rating => real().nullable()();
  IntColumn get ratingCount => integer().nullable()();
  IntColumn get runtimeMinutes => integer().nullable()();
  TextColumn get contentRating => text().nullable()();
  TextColumn get status => text().nullable()();
  TextColumn get originalLanguage => text().nullable()();
  TextColumn get homepage => text().nullable()();

  /// TMDB 电视剧分组规则；NULL = 使用源默认季集编排。
  TextColumn get episodeGroupId => text().nullable()();

  /// v99 字段锁（对标 Jellyfin `LockedFields`）：逗号分隔的可锁字段名集合，
  /// 例如 `title,overview,cover`。NULL / 空 = 无锁。用户手改过的字段进这里，
  /// 下一次刮削一律保留旧值。值域由 `VideoMetadataLockableField` 维护，未知值
  /// 静默忽略以保持前向兼容（新版本加的锁在旧版本里只是不生效，不会炸库）。
  TextColumn get lockedFields => text().nullable()();
  IntColumn get updatedAt => integer()();

  @override
  List<String> get customConstraints => <String>[
    'CHECK ((collection_id IS NULL) != (book_uid IS NULL))',
  ];

  @override
  List<Set<Column>> get uniqueKeys => <Set<Column>>[
    <Column>{collectionId},
    <Column>{bookUid},
  ];
}

// ── video_metadata_seasons ──────────────────────────────────────────
@DataClassName('VideoMetadataSeasonRow')
class VideoMetadataSeasons extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get workId => integer().references(
    VideoMetadataWorks,
    #id,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get seasonNumber => integer()();
  TextColumn get title => text().nullable()();
  TextColumn get overview => text().nullable()();
  TextColumn get premiereDate => text().nullable()();
  TextColumn get endDate => text().nullable()();
  IntColumn get year => integer().nullable()();
  IntColumn get episodeCount => integer().nullable()();
  RealColumn get rating => real().nullable()();
  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => <Set<Column>>[
    <Column>{workId, seasonNumber},
  ];
}

// ── video_metadata_episodes ─────────────────────────────────────────
@DataClassName('VideoMetadataEpisodeRow')
@TableIndex(name: 'idx_video_metadata_episodes_book', columns: {#bookUid})
class VideoMetadataEpisodes extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get seasonId => integer().references(
    VideoMetadataSeasons,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// 可选的本地分集绑定。删视频只解绑，源侧季集骨架继续保留供重链。
  /// v110 起**不再唯一**：一个文件可以绑多条分集行（AniDB FILE 的 other
  /// episodes——`01-02` 合集文件覆盖两集；Shoko `CrossRef_File_Episode` 一文件
  /// 多集）。播放进度仍按文件（`video_books`）记，看完一个文件两集都算完成。
  TextColumn get bookUid => text().nullable().references(
    VideoBooks,
    #bookUid,
    onDelete: KeyAction.setNull,
  )();
  IntColumn get episodeNumber => integer()();
  IntColumn get absoluteNumber => integer().nullable()();
  TextColumn get title => text().nullable()();
  TextColumn get overview => text().nullable()();
  TextColumn get airDate => text().nullable()();
  IntColumn get year => integer().nullable()();
  RealColumn get rating => real().nullable()();
  IntColumn get ratingCount => integer().nullable()();
  IntColumn get runtimeMinutes => integer().nullable()();

  /// v109：绑到这一集的文件的 AniDB 集身份（Shoko `CrossRef_AniDB_TMDB_Episode`
  /// 在本仓的落点）：AniDB eid、原生集号（`04` / `S1`）、与 TMDB 集对上的评级
  /// （`dateAndTitle` … `dateKinda`；null = 没经 TMDB 链接、按文件名落的；`userVerified` =
  /// 按用户指定绑的，那条指定撤掉之后是 `none`）。
  /// AniDB 原生编号与 TMDB (季, 集) 两套并存，UI 可同时呈现。
  IntColumn get anidbEpisodeId => integer().nullable()();
  TextColumn get anidbEpisodeNumber => text().nullable()();
  TextColumn get anidbMatchRating => text().nullable()();
  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => <Set<Column>>[
    <Column>{seasonId, episodeNumber},
  ];
}

// ── video_episode_binding_overrides ─────────────────────────────────
/// v111：用户手动钉死的「文件 → 卡片 (季, 集)」绑定（Shoko
/// `CrossRef_AniDB_TMDB_Episode.MatchRating = UserVerified`）。刮削时协调器把它
/// 当作最高优先级的分集键：AniDB 集级链接、文件名解析都不再改这一集。编号始终是作品现在那张
/// 卡片上的：刮削给卡片换编号时在同一个事务里改写这里（`moveVideoEpisodePins`）。分集行的
/// `anidb_match_rating` 写 `userVerified`。删视频随 FK 一起清；清除手动指定即删行。
@DataClassName('VideoEpisodeBindingOverrideRow')
class VideoEpisodeBindingOverrides extends Table {
  TextColumn get bookUid =>
      text().references(VideoBooks, #bookUid, onDelete: KeyAction.cascade)();
  IntColumn get seasonNumber => integer()();
  IntColumn get episodeNumber => integer()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{bookUid};
}

// ── video_directory_seasons ─────────────────────────────────────────
/// v193：用户给**目录**指定的季号：目录里现有的和以后新增的文件都算这一季（0 = 特别篇）。
/// 只定季号，集号照旧看文件名。逐文件的 [VideoEpisodeBindingOverrides] 压过它，它压过文件名、
/// 目录名、资料源推断出的一切季号；目录嵌套时最近的一层说了算（引擎 `AssignedDirectorySeasons`）。
///
/// 身份是目录的逻辑路径，不带来源 id：来源删掉重加、换根都由路径列清单
/// （`storedPathColumnsAt`）统一改写，指定跟着目录走。目录删掉时行留着——同一个目录再出现，
/// 用户当初的选择仍然成立；取消指定即删行。
@DataClassName('VideoDirectorySeasonRow')
class VideoDirectorySeasons extends Table {
  TextColumn get directoryPath => text().map(const StoredPathConverter())();
  IntColumn get seasonNumber => integer()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{directoryPath};
}

// ── video_collection_section_overrides ──────────────────────────────
/// v167：用户指定的「文件 → 合集分栏」（拍板台 iR6ccUys9H）。合集详情页 / 播放器
/// 剧集面板 / 「为合集获取字幕」的季分栏默认按文件名现场派生（见引擎
/// `collection_season_groups.dart`）；文件名推断不了或推断错（`01`–`08` 的短篇其实
/// 是特典、NCOP 文件名里带集号）时，用户或 AI 在这里钉死它属于哪一栏。
///
/// **稀疏覆盖**：没有行 = 照旧派生（存量零迁移，派生语义原样保留）。身份是文件
/// （`book_uid`），不是合集成员行：合并合集、拆并作品、重新刮削都不碰这张表，指定
/// 跟着文件走。删视频随 FK 一起清；改回「自动」即删行。随备份「视频」类别走
/// （同 `video_episode_binding_overrides`）。
@DataClassName('VideoCollectionSectionOverrideRow')
class VideoCollectionSectionOverrides extends Table {
  TextColumn get bookUid =>
      text().references(VideoBooks, #bookUid, onDelete: KeyAction.cascade)();

  /// 分栏键，与引擎派生键同一值域：`s<N>`（N ≥ 1，第 N 季）或 `extras`（PV·特典）。
  /// 写入口只接受这两种形状（引擎 `isValidCollectionSectionKey`）；读到别的形状按
  /// 「没有指定」处理。
  TextColumn get sectionKey => text()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{bookUid};
}

// ── video_metadata_people / characters ──────────────────────────────
// TEXT 主键由抓取层生成（首个可用 provider + 外部 id；无 id 时使用规范化内容 hash），
// 让一次事务可在插入 credit 前确定引用，并允许多个 provider identity 汇聚到同一人。
@DataClassName('VideoMetadataPersonRow')
class VideoMetadataPeople extends Table {
  TextColumn get personKey => text()();
  TextColumn get name => text()();
  TextColumn get originalName => text().nullable()();
  TextColumn get biography => text().nullable()();
  TextColumn get birthday => text().nullable()();
  TextColumn get deathday => text().nullable()();
  IntColumn get gender => integer().nullable()();
  TextColumn get placeOfBirth => text().nullable()();
  TextColumn get profileUrl => text().nullable()();
  TextColumn get profilePath =>
      text().nullable().map(const StoredPathConverter())();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{personKey};
}

@DataClassName('VideoMetadataCharacterRow')
class VideoMetadataCharacters extends Table {
  TextColumn get characterKey => text()();
  TextColumn get name => text()();

  /// v119：角色日文原名（MAL `/characters/{id}` 的 `name_kanji`）。[name] 是刮削源
  /// 的显示名（AniDB / MAL 多为罗马音）；视频字幕 AI 校对的专名表要的是日文写法。
  /// NULL = 源没给 / 没取（AniDB anime XML 不带角色日文名）。
  TextColumn get originalName => text().nullable()();
  TextColumn get description => text().nullable()();
  TextColumn get imageUrl => text().nullable()();
  TextColumn get imagePath =>
      text().nullable().map(const StoredPathConverter())();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{characterKey};
}

// ── video_metadata_provider_identities / raw_snapshots ───────────────
@DataClassName('VideoMetadataProviderIdentityRow')
@TableIndex(
  name: 'idx_video_metadata_identity_external',
  columns: {#provider, #externalId},
)
class VideoMetadataProviderIdentities extends Table {
  /// 抓取层稳定键：`<owner-kind>:<owner-key>:<provider>`。
  TextColumn get identityKey => text()();
  IntColumn get workId => integer().nullable().references(
    VideoMetadataWorks,
    #id,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get seasonId => integer().nullable().references(
    VideoMetadataSeasons,
    #id,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get episodeId => integer().nullable().references(
    VideoMetadataEpisodes,
    #id,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get personKey => text().nullable().references(
    VideoMetadataPeople,
    #personKey,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get characterKey => text().nullable().references(
    VideoMetadataCharacters,
    #characterKey,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get provider => text()();
  TextColumn get externalId => text()();
  TextColumn get externalUrl => text().nullable()();
  BoolColumn get isPrimary => boolean().withDefault(const Constant(false))();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{identityKey};

  @override
  List<String> get customConstraints => <String>[
    'CHECK ((work_id IS NOT NULL) + (season_id IS NOT NULL) + '
        '(episode_id IS NOT NULL) + (person_key IS NOT NULL) + '
        '(character_key IS NOT NULL) = 1)',
  ];

  @override
  List<Set<Column>> get uniqueKeys => <Set<Column>>[
    <Column>{workId, provider},
    <Column>{seasonId, provider},
    <Column>{episodeId, provider},
    <Column>{personKey, provider},
    <Column>{characterKey, provider},
  ];
}

@DataClassName('VideoMetadataRawSnapshotRow')
class VideoMetadataRawSnapshots extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get identityKey => text().references(
    VideoMetadataProviderIdentities,
    #identityKey,
    onDelete: KeyAction.cascade,
  )();

  /// `details` / `credits` / `images` / `season` / `episode` 等响应类别。
  TextColumn get snapshotKind => text()();
  TextColumn get locale => text().nullable()();
  TextColumn get etag => text().nullable()();
  TextColumn get rawJson => text()();
  IntColumn get fetchedAt => integer()();
  IntColumn get expiresAt => integer().nullable()();

  @override
  List<Set<Column>> get uniqueKeys => <Set<Column>>[
    <Column>{identityKey, snapshotKind},
  ];
}

// ── video_metadata_terms / work_terms ───────────────────────────────
@DataClassName('VideoMetadataTermRow')
class VideoMetadataTerms extends Table {
  /// 抓取层稳定键：`<kind>:<normalized-name>`。
  TextColumn get termKey => text()();
  TextColumn get kind => text()(); // genre / studio / country / keyword
  TextColumn get name => text()();
  TextColumn get normalizedName => text()();

  @override
  Set<Column> get primaryKey => <Column>{termKey};

  @override
  List<Set<Column>> get uniqueKeys => <Set<Column>>[
    <Column>{kind, normalizedName},
  ];
}

@DataClassName('VideoMetadataWorkTermRow')
class VideoMetadataWorkTerms extends Table {
  IntColumn get workId => integer().references(
    VideoMetadataWorks,
    #id,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get termKey => text().references(
    VideoMetadataTerms,
    #termKey,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => <Column>{workId, termKey};
}

// ── video_metadata_credits ──────────────────────────────────────────
@DataClassName('VideoMetadataCreditRow')
class VideoMetadataCredits extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get workId => integer().nullable().references(
    VideoMetadataWorks,
    #id,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get seasonId => integer().nullable().references(
    VideoMetadataSeasons,
    #id,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get episodeId => integer().nullable().references(
    VideoMetadataEpisodes,
    #id,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get personKey => text().references(
    VideoMetadataPeople,
    #personKey,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get characterKey => text().nullable().references(
    VideoMetadataCharacters,
    #characterKey,
    onDelete: KeyAction.setNull,
  )();

  /// director / writer / actor / guest / voice_actor / producer 等。
  TextColumn get creditKind => text()();
  TextColumn get roleName => text().withDefault(const Constant(''))();
  TextColumn get department => text().nullable()();
  TextColumn get job => text().nullable()();
  TextColumn get language => text().nullable()();
  TextColumn get providerCreditId => text().nullable()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();

  @override
  List<String> get customConstraints => <String>[
    'CHECK ((work_id IS NOT NULL) + (season_id IS NOT NULL) + '
        '(episode_id IS NOT NULL) = 1)',
  ];

  @override
  List<Set<Column>> get uniqueKeys => <Set<Column>>[
    <Column>{workId, personKey, creditKind, roleName},
    <Column>{seasonId, personKey, creditKind, roleName},
    <Column>{episodeId, personKey, creditKind, roleName},
  ];
}

// ── video_metadata_images ───────────────────────────────────────────
// 保存远端候选与已落地图片。现有 MediaImages / coverPath 仍是 UI 兼容投影。
@DataClassName('VideoMetadataImageRow')
class VideoMetadataImages extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get workId => integer().nullable().references(
    VideoMetadataWorks,
    #id,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get seasonId => integer().nullable().references(
    VideoMetadataSeasons,
    #id,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get episodeId => integer().nullable().references(
    VideoMetadataEpisodes,
    #id,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get personKey => text().nullable().references(
    VideoMetadataPeople,
    #personKey,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get characterKey => text().nullable().references(
    VideoMetadataCharacters,
    #characterKey,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get provider => text()();

  /// poster / backdrop / logo / disc / banner / thumb / landscape / clearart。
  TextColumn get kind => text()();
  IntColumn get position => integer().withDefault(const Constant(0))();
  TextColumn get language => text().nullable()();
  TextColumn get remoteUrl => text()();
  TextColumn get localPath =>
      text().nullable().map(const StoredPathConverter())();
  IntColumn get width => integer().nullable()();
  IntColumn get height => integer().nullable()();
  RealColumn get rating => real().nullable()();
  IntColumn get voteCount => integer().nullable()();
  TextColumn get sha256 => text().nullable()();
  IntColumn get updatedAt => integer()();

  @override
  List<String> get customConstraints => <String>[
    'CHECK ((work_id IS NOT NULL) + (season_id IS NOT NULL) + '
        '(episode_id IS NOT NULL) + (person_key IS NOT NULL) + '
        '(character_key IS NOT NULL) = 1)',
  ];

  @override
  List<Set<Column>> get uniqueKeys => <Set<Column>>[
    <Column>{workId, kind, position},
    <Column>{seasonId, kind, position},
    <Column>{episodeId, kind, position},
    <Column>{personKey, kind, position},
    <Column>{characterKey, kind, position},
  ];
}

// ── video_metadata_extras（v77：作品预告片 / 花絮）────────────────────
// 在线附件不创建 VideoBook；本地附件复用已经入库的 VideoBook 并以 bookUid 关联。
// extraKey 由上层生成稳定身份：`local:<bookUid>` 或 `<provider>:<video-id>`。
@DataClassName('VideoMetadataExtraRow')
class VideoMetadataExtras extends Table {
  TextColumn get extraKey => text()();
  IntColumn get workId => integer().references(
    VideoMetadataWorks,
    #id,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get bookUid => text().nullable().unique().references(
    VideoBooks,
    #bookUid,
    onDelete: KeyAction.setNull,
  )();

  /// trailer / teaser / clip / featurette / interview / behind_the_scenes /
  /// deleted_scene / short / scene / sample / extra。
  TextColumn get kind => text()();
  TextColumn get sourceKind => text()(); // local / online
  TextColumn get title => text()();
  TextColumn get provider => text().nullable()();
  TextColumn get providerVideoId => text().nullable()();
  TextColumn get site => text().nullable()();
  TextColumn get remoteUrl => text().nullable()();
  TextColumn get thumbnailUrl => text().nullable()();
  TextColumn get thumbnailPath =>
      text().nullable().map(const StoredPathConverter())();
  IntColumn get durationMs => integer().nullable()();
  BoolColumn get official => boolean().withDefault(const Constant(false))();
  TextColumn get language => text().nullable()();
  TextColumn get publishedAt => text().nullable()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{extraKey};

  @override
  List<String> get customConstraints => <String>[
    "CHECK (source_kind IN ('local', 'online'))",
    "CHECK ((source_kind = 'local' AND book_uid IS NOT NULL) OR "
        "(source_kind = 'online' AND remote_url IS NOT NULL))",
  ];
}

// ── video_source_scrape_settings / runs ─────────────────────────────
@DataClassName('VideoSourceScrapeSettingRow')
class VideoSourceScrapeSettings extends Table {
  IntColumn get sourceId =>
      integer().references(MediaSources, #id, onDelete: KeyAction.cascade)();

  BoolColumn get enabled => boolean().withDefault(const Constant(true))();

  /// NULL = 继承全局默认；非空 = tmdb / douban / bangumi / anilist。
  TextColumn get providerOverride => text().nullable()();

  /// v99 来源级资料语言覆盖（对标 Jellyfin `LibraryOptions
  /// .PreferredMetadataLanguage` / Kodi 的 per-path 设置）：BCP-47 语言标签，
  /// NULL / 空白 = 跟随全局 `video_metadata_locale`。
  TextColumn get metadataLocale => text().nullable()();
  BoolColumn get autoAfterScan =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get writeNfo => boolean().withDefault(const Constant(true))();
  BoolColumn get writeImages => boolean().withDefault(const Constant(true))();
  BoolColumn get fanartEnabled => boolean().withDefault(const Constant(true))();
  TextColumn get nfoPolicy =>
      text().withDefault(const Constant('missingOnly'))();
  TextColumn get imagePolicy =>
      text().withDefault(const Constant('missingOnly'))();
  BoolColumn get allowExternalOverwrite =>
      boolean().withDefault(const Constant(false))();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{sourceId};
}

@DataClassName('VideoSourceScrapeRunRow')
@TableIndex.sql(
  'CREATE INDEX idx_video_scrape_runs_source_started ON video_source_scrape_runs (source_id, started_at DESC)',
)
class VideoSourceScrapeRuns extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// NULL 表示「全部来源」批次，或来源行删除后保留的审计摘要。
  IntColumn get sourceId => integer().nullable().references(
    MediaSources,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get scope => text()(); // source / all
  TextColumn get status => text()(); // queued / running / completed / ...
  TextColumn get provider => text().nullable()();
  TextColumn get phase => text().nullable()();
  IntColumn get totalWorks => integer().withDefault(const Constant(0))();
  IntColumn get processedWorks => integer().withDefault(const Constant(0))();
  IntColumn get succeededWorks => integer().withDefault(const Constant(0))();
  IntColumn get failedWorks => integer().withDefault(const Constant(0))();
  IntColumn get pendingConfirmations =>
      integer().withDefault(const Constant(0))();
  TextColumn get currentWorkTitle => text().nullable()();
  TextColumn get summaryJson => text().nullable()();
  TextColumn get lastError => text().nullable()();
  IntColumn get startedAt => integer()();
  IntColumn get updatedAt => integer()();
  IntColumn get finishedAt => integer().nullable()();
}

// ── video_sidecar_artifacts ─────────────────────────────────────────
@DataClassName('VideoSidecarArtifactRow')
@TableIndex(
  name: 'idx_video_sidecar_artifacts_source_run',
  columns: {#sourceId, #runId},
)
class VideoSidecarArtifacts extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// 来源移除只解除关联；媒体旁已有文件及本行 hash/所有权记录全部保留。
  IntColumn get sourceId => integer().nullable().references(
    MediaSources,
    #id,
    onDelete: KeyAction.setNull,
  )();
  IntColumn get runId => integer().nullable().references(
    VideoSourceScrapeRuns,
    #id,
    onDelete: KeyAction.setNull,
  )();
  IntColumn get workId => integer().nullable().references(
    VideoMetadataWorks,
    #id,
    onDelete: KeyAction.setNull,
  )();
  IntColumn get seasonId => integer().nullable().references(
    VideoMetadataSeasons,
    #id,
    onDelete: KeyAction.setNull,
  )();
  IntColumn get episodeId => integer().nullable().references(
    VideoMetadataEpisodes,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get artifactKind => text()(); // nfo / poster / backdrop / ...

  /// 规范绝对路径；同一个物理 sidecar 只保留一条所有权记录。
  TextColumn get path => text().unique().map(const StoredPathConverter())();
  TextColumn get sha256 => text()();
  IntColumn get fileSize => integer().nullable()();
  TextColumn get generatorVersion => text()();
  TextColumn get writePolicy => text()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  /// owner 被删后三个 FK 可全部 setNull，artifact 审计行仍有效；但任一时刻不能同时
  /// 冒充多个层级的资产。
  @override
  List<String> get customConstraints => <String>[
    'CHECK ((work_id IS NOT NULL) + (season_id IS NOT NULL) + '
        '(episode_id IS NOT NULL) <= 1)',
  ];
}

// ── durable video download pipeline（v78）────────────────────────────
//
// 下载任务是跨进程、跨重启的工作流真相源。`lifecycle` 只表达任务是否还能推进，
// `stage` 只表达当前推进到哪一步；失败/需关注不能靠把 stage 改成 `failed` 来编码，
// 否则恢复时无法知道该从下载、字幕还是整理阶段继续。
abstract final class VideoDownloadJobLifecycle {
  static const String active = 'active';
  static const String needsAttention = 'needsAttention';
  static const String completed = 'completed';
  static const String failed = 'failed';
  static const String cancelled = 'cancelled';
}

abstract final class VideoDownloadJobStage {
  static const String enqueue = 'enqueue';
  static const String download = 'download';
  static const String organize = 'organize';
  static const String subtitle = 'subtitle';
  static const String import = 'import';
  static const String scrape = 'scrape';

  /// 全部取值（与表上 `stage` 的 CHECK 同一组）；管线的阶段处理器登记表按它核对覆盖。
  static const List<String> values = <String>[
    enqueue,
    download,
    organize,
    subtitle,
    import,
    scrape,
  ];
}

/// 网页播放器自动制卡队列（schema v93）。
///
/// 观看网页流媒体（Netflix 等）时点「制卡」**只入队**：观看档可能是硬件 DRM 的 4K 窗口宿主
/// 模式（画面不可捕获、无本地媒体源），录不了句子音频/截不了帧。之后在可捕获的 1080p
/// 内置档里按队列逐句重放：seek → 播 → WASAPI loopback 录音 + 截帧 → 走沉浸制卡引擎落卡。
/// 每行冻结点击那一刻的 Anki 字段 JSON（词典释义等）与 cue 时间窗；重放只补媒体。
///
/// 设备本地：含站点页 URL、本机重放状态，不进备份/同步（与 `video_download_jobs` 同列
/// 于 backup 的 device-local 清单）。
@DataClassName('WebMineQueueRow')
class WebMineQueue extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// 书架流媒体书 uid（`video/stream/…`）。
  TextColumn get bookUid => text()();

  /// 站点内视频身份（`fushiVideoKey`，如 Netflix 的 `/watch/<id>`）与页面 URL（重放时导航）。
  TextColumn get videoKey => text()();
  TextColumn get href => text()();

  IntColumn get cueStartMs => integer()();
  IntColumn get cueEndMs => integer()();

  /// 制卡句（多句合并后的整句）与锚点 cue 原句。
  TextColumn get sentence => text()();
  TextColumn get cueSentence => text().nullable()();

  /// 制卡句时间窗内主 / 副字幕流各自的原文（v187，拍板台 `design-di6Ket2Np7-web-queue`），
  /// 落卡时渲染 `{primary-subtitle}` / `{secondary-subtitle}`。入队那一刻冻结（与 [fieldsJson]
  /// 同理：重放时字幕轨可能已换）。某条流没开 / 窗内无字幕 = NULL；v187 之前入队的行全 NULL。
  TextColumn get primarySubtitle => text().nullable()();
  TextColumn get secondarySubtitle => text().nullable()();

  /// 弹窗点击时的 Anki 字段映射（`Map<String,String>` JSON），重放时原样喂引擎。
  TextColumn get fieldsJson => text()();

  /// [WebMineQueueStatus]。
  TextColumn get status => text().withDefault(const Constant('pending'))();
  TextColumn get error => text().nullable()();

  /// 成功后的 Anki note id（AnkiDroid 后端恒 null）。
  IntColumn get noteId => integer().nullable()();

  IntColumn get createdAt => integer()();
  IntColumn get minedAt => integer().nullable()();
}

abstract final class WebMineQueueStatus {
  static const String pending = 'pending';
  static const String done = 'done';
  static const String failed = 'failed';
}

/// 设备端「待发制卡」队列（schema v116）。
///
/// 制卡后端（AnkiConnect / 互联 host 等）不可达、或处于批量模式时，卡片先入队、
/// 稍后补发。载荷是 `ForwardedMinePayload` 的 JSON（含媒体字节），落在
/// `<support>/pending_mine_queue/<id>.json`——文件名由 [id] 派生，所以表里没有
/// 路径列；本表只存列表显示与重试调度所需的元数据。
///
/// 设备本地：载荷文件只在本机、状态只对本机后端有意义，不进备份/同步（与
/// `web_mine_queue` 同列于 backup 的 device-local 清单）。
@DataClassName('PendingMineRow')
class PendingMineQueue extends Table {
  /// 128-bit 随机 hex；同时决定载荷文件名。
  TextColumn get id => text()();

  /// 入队时刻（毫秒）。
  IntColumn get createdAt => integer()();

  /// 列表显示用的词条与读音。
  TextColumn get expression => text()();
  TextColumn get reading => text().withDefault(const Constant(''))();

  /// [PendingMineStatus]。
  TextColumn get status => text().withDefault(const Constant('pending'))();

  /// 已尝试补发次数与最近一次失败信息 / 时刻（毫秒）。
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();
  IntColumn get lastAttemptAt => integer().nullable()();

  /// 制卡来源设备（同步 deviceId）。null = 本机制的；非 null = 经跨设备中转
  /// 收到、由本机（落地设备）负责交给 Anki 的。
  TextColumn get originDeviceId => text().nullable()();

  /// 本机制的卡是否已上传到同步后端的中转命名空间。上传过的卡落地后要先删掉远端
  /// 那份，否则落地设备会再落一次。
  BoolColumn get uploaded => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

abstract final class PendingMineStatus {
  static const String pending = 'pending';
  static const String sending = 'sending';
  static const String failed = 'failed';

  /// 已交给 Anki，但远端中转命名空间还有这张卡的记录（本机上传过，或它来自其他
  /// 设备），等下一轮同步清理远端后再删行。
  static const String landed = 'landed';

  /// 制卡时这台设备的去向还没定（没选过去向的互联 client、本机没有 Anki，拍板台 pr5205b）：
  /// 卡先冻结在这里，不补发、不上传给落地设备。去向定了以后由待发队列层放行
  /// （`PendingMiningAnkiRepository.flush`）：交给队列（→ [pending]）或按新去向落卡后出队。
  static const String awaitingDestination = 'awaiting_destination';
}

/// 字幕书与远端（流式）音频的绑定（schema v137）。
///
/// 目前只有 Audiobookshelf：一本 [SrtBooks] 的音频不在本机磁盘上，而是在用户自己的
/// 服务器上按需流式播放。**不**把 `abs://…` 塞进 `srt_books.audio_paths_json`——那一列
/// 有二十多个消费者（删除判据、数据根迁移、路径重定位、互联音频包、断链检测）都把它当
/// 本机绝对路径，塞进去会让它们静默出错。字幕书本身保持「只有字幕」的形态（音频路径
/// 恒为空），音频来源记在这里；没有绑定行的字幕书走原来的本地路径，行为完全不变。
///
/// 设备本地：[serverConfigId] 指向本机设置里的服务器配置，对别的设备没有意义，不进
/// 备份 / 同步（与 `pending_mine_queue` 同列于 backup 的 device-local 清单）。
/// 与 `srt_books` 之间没有外键（项目惯例：逻辑外键），删除字幕书时在
/// `deleteSrtBookByUid` 的同一事务里清掉本行。
@DataClassName('RemoteAudioBindingRow')
class RemoteAudioBindings extends Table {
  /// 绑定的 [SrtBooks.uid]；一本字幕书至多一条绑定。
  TextColumn get srtBookUid => text()();

  /// 远端协议：`audiobookshelf` / `jellyfin`。
  TextColumn get provider => text()();

  /// 本机设置里的服务器配置 id（Audiobookshelf）/ 账号 id（Jellyfin）。
  TextColumn get serverConfigId => text()();

  /// 服务器上的条目 id。
  TextColumn get itemId => text()();

  /// 播客单集 id；null = 有声书条目本身。
  TextColumn get episodeId => text().nullable()();

  /// 音轨表 JSON：`[{ino, startOffsetMs, durationMs, mime, size, filename}]`。同时是
  /// 服务器重扫后「音轨变了没」的指纹：变了就要按新偏移重切字幕时间轴。
  TextColumn get tracksJson => text()();

  /// 字幕从哪来：`local`（用户选的本机文件）或 `server:<ino>`（服务器条目里的文件）。
  TextColumn get subtitleOrigin =>
      text().withDefault(const Constant('local'))();

  /// 毫秒。
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  /// 本机最后一次真的听过 / 拖过这本书的时刻（毫秒）；null = 本机从没写过进度。
  /// 开书时拿它和服务器进度的 `lastUpdate` 比，决定谁的位置更新。**不能复用
  /// [updatedAt]**：重切字幕、改字幕来源也会刷新 [updatedAt]，那样会把「改过绑定」
  /// 误判成「本机后听的」，别的设备的新进度就被本机旧位置盖掉。
  IntColumn get localProgressAt => integer().nullable()();

  /// v138：本机最后一次与服务器进度一致时，服务器记的 `lastUpdate`（毫秒，**服务器
  /// 时钟**）；null = 从没对齐过。开书时服务器 `lastUpdate` 比它新 = 别的设备写过。
  /// 只和服务器给的时刻比，不和本机时钟比（两台机器的时钟差不进判定）。
  IntColumn get serverProgressAt => integer().nullable()();

  /// v138：本机最后一次与服务器进度一致的时刻（毫秒，**本机时钟**）；null = 从没对齐
  /// 过。[localProgressAt] 比它新 = 本机有还没推上去的进度。
  IntColumn get progressSyncedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => {srtBookUid};
}

/// 书架条目是媒体服务器（目前只有 Jellyfin）上的哪个条目，以及两边进度上次对齐到哪里
/// （schema v195）。
///
/// 一个书架条目至多一行：从哪台下载 / 在哪台在线播放就记哪台。服务器用「账号 id」认
/// （[accountId]），地址、线路、服务器名怎么改都不影响归属；账号登出后行留着不动（休眠），
/// 同一账号重新登录就接着同步。
///
/// 「还没推上去的进度」不另存队列：本机位置的戳与 [syncedLocalAt] 不同就是待推。
///
/// 设备本地：[accountId] 指向本机登录着的账号，对齐基线描述的是**本机这份**位置，都不进
/// 备份 / 互联同步；位置本身照旧由各自的同步携带。书 / 有声书删除时在同一事务里清掉
/// （逻辑外键，没有级联）。
@DataClassName('MediaServerBookLinkRow')
class MediaServerBookLinks extends Table {
  /// 归属挂在哪一侧：`epub`（[EpubBooks.uid]，含漫画 / PDF）/ `srt`（[SrtBooks.uid]）。
  TextColumn get hostKind => text()();
  TextColumn get hostUid => text()();

  /// 服务器种类：目前恒为 `jellyfin`。
  TextColumn get provider => text()();

  /// 账号 id（Jellyfin 的用户 GUID，每个服务器数据库随机生成）。不是凭据。
  TextColumn get accountId => text()();

  /// 服务器条目 id；「整个文件夹当一本」的有声书是文件夹 id。
  TextColumn get itemId => text()();

  /// 服务器给这个条目记位置的单位：`fraction`（全书比例）/ `page` / `audio`（毫秒）。由
  /// 服务器上的文件格式决定，与它在本机被导入成什么无关。
  TextColumn get positionUnit => text()();

  /// 有声书的音轨表 JSON（形状同 [RemoteAudioBindings.tracksJson]，`ino` = 条目 id）；
  /// null = 还没问过服务器 / 不是有声书。
  TextColumn get tracksJson => text().nullable()();

  /// 上次两边一致时本机位置的戳（毫秒）；null = 从没对齐过。
  IntColumn get syncedLocalAt => integer().nullable()();

  /// 上次两边一致时服务器那条记录的样子（条目 + 位置 + 已读 + 时刻的拼串，只做相等比较）；
  /// null = 从没对齐过。
  TextColumn get syncedServerMark => text().nullable()();

  /// 毫秒。
  IntColumn get createdAt => integer()();

  @override
  Set<Column> get primaryKey => {hostKind, hostUid};
}

@DataClassName('VideoDownloadJobRow')
@TableIndex(
  name: 'idx_video_download_jobs_backend_task',
  columns: {#backendKind, #backendTaskId},
)
@TableIndex.sql(
  'CREATE INDEX idx_video_download_jobs_claim ON video_download_jobs (lifecycle, next_attempt_at, priority DESC, created_at)',
)
@TableIndex.sql(
  'CREATE UNIQUE INDEX idx_video_download_jobs_fingerprint_torrent ON video_download_jobs (fingerprint, torrent_hash) WHERE torrent_hash IS NOT NULL',
)
// v184：按种子身份（hash / 后端任务 id，大小写不敏感）定向找任务，不再全表扫描；目标来源
// 索引服务按来源改绑 / 清理的语句与删来源时外键 SET NULL 的子表查找。
@TableIndex.sql(
  'CREATE INDEX idx_video_download_jobs_torrent_hash ON video_download_jobs (lower(torrent_hash)) WHERE torrent_hash IS NOT NULL',
)
@TableIndex.sql(
  'CREATE INDEX idx_video_download_jobs_backend_task_id ON video_download_jobs (lower(backend_task_id)) WHERE backend_task_id IS NOT NULL',
)
@TableIndex(
  name: 'idx_video_download_jobs_target_source',
  columns: {#targetSourceId},
)
// v184：按元数据身份（provider + 外部 id，去空白、大小写不敏感）定向找任务——订阅 / 发现
// 页的在场判定、发现页字幕搜索与在库状态、首页「已更新未看」都按它查，不再全表扫描
// （BUG-5873）。表达式与 `getVideoDownloadJobsByMetadataIdentities` 发出的比较逐字相同。
@TableIndex.sql(
  'CREATE INDEX idx_video_download_jobs_metadata_identity ON video_download_jobs (lower(trim(metadata_provider)), lower(trim(external_id)))',
)
class VideoDownloadJobs extends Table {
  /// 调用方生成的稳定任务 id；不能用自增 id 充当跨崩溃幂等键。
  TextColumn get jobId => text()();

  /// 资源来源与用户选中的来源条目身份（例如 provider + torrent item id）。
  TextColumn get resourceProvider => text()();
  TextColumn get selectedResourceId => text()();

  /// 允许持久化的下载 locator 只有 magnet。Torznab 临时 HTTP/metainfo URL 含短期
  /// token，绝不能落库；需要时用 selectedResourceId 向 provider 重新 resolve。
  TextColumn get magnetUri => text().nullable()();
  TextColumn get resourceTitle => text().nullable()();

  /// torrent 在后端确认 enqueue 后才一定可得，故保持 nullable。
  TextColumn get torrentHash => text().nullable()();

  /// 发现/元数据身份。两列必须同时为空或同时有值。
  TextColumn get metadataProvider => text().nullable()();
  TextColumn get externalId => text().nullable()();
  TextColumn get mediaKind => text()();
  TextColumn get discoveryCategory => text().nullable()();
  TextColumn get title => text()();
  IntColumn get year => integer().nullable()();
  IntColumn get season => integer().nullable()();
  TextColumn get coverUrl => text().nullable()();

  /// v94：发现页完整身份快照（`VideoMediaReference` 的 JSON：原名/别名/全部
  /// 外部 id）。修 BUG-2003——修前入队只留显示名 + 单 provider id，刮削与字幕
  /// 在下游各自从残渣重新猜身份。NULL = 旧任务/手动任务，走旧行为。
  TextColumn get identityJson => text().nullable()();

  /// 后端连接身份与去重身份。敏感凭据不进数据库；backendProfileId 是下载配置档
  /// 的字符串身份，不是 Fushi 用户 Profile，故没有 FK 到 Profiles。
  TextColumn get backendKind => text()();
  TextColumn get backendTaskId => text().nullable()();
  TextColumn get backendProfileId => text().nullable()();
  TextColumn get fingerprint => text()();
  TextColumn get category => text().nullable()();

  /// 目标来源库/合集被删时任务审计仍保留，只解除绑定。
  IntColumn get targetSourceId => integer().nullable().references(
    MediaSources,
    #id,
    onDelete: KeyAction.setNull,
  )();
  IntColumn get collectionId => integer().nullable().references(
    MediaCollections,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get organizationPolicy =>
      text().withDefault(const Constant('library'))();
  TextColumn get subtitlePolicy =>
      text().withDefault(const Constant('bestEffort'))();

  /// v184：整理阶段认出的发布载荷形态（引擎 `ReleasePayload` 的 `.stored`：`loose` /
  /// `disc` / `siblingWorks` / `collectionPack`）。NULL = 还没整理（入队 / 下载阶段），或
  /// 不落视频库的形态（发现导入 / 只下载）。整理之后的入库、字幕、删除、补救只读它，
  /// 不再从文件行反推形态。
  TextColumn get releasePayload => text().nullable()();

  /// v185：用户手选的字幕条目钉选（[VideoDownloadSubtitlePin]：来源 + 条目 id + 语言，拍板台
  /// `design-b3-n1-jimaku-pin`）。NULL = 没钉选，字幕阶段按全局字幕语言 + 作品身份自动匹配；
  /// 有值时字幕阶段只在这个条目里按包内真实文件名对位。
  TextColumn get subtitlePin => text()
      .named('subtitle_pin_json')
      .nullable()
      .map(const VideoDownloadSubtitlePinConverter())();

  /// v185：边下边播——下载途中已提前整理并入库的时刻（拍板台
  /// `design-b3-n1-play-while-dl`）。NULL = 没提前入库。任务仍停在 `download` 阶段被跟踪
  /// 进度；下完后整理阶段认领已落位的文件、照常补字幕与刮削。「文件还没进受管来源」的
  /// 判据（订阅改目标来源、来源失效改绑）按这一列区分下载中的任务，不再只看阶段。
  IntColumn get importedEarlyAt => integer().nullable()();

  /// 下载后端观察到的保存根与最终应落到 source library 下的相对根。
  TextColumn get observedSavePath =>
      text().nullable().map(const StoredPathConverter())();
  TextColumn get targetRelativeRoot => text().nullable()();

  TextColumn get lifecycle =>
      text().withDefault(const Constant(VideoDownloadJobLifecycle.active))();
  TextColumn get stage =>
      text().withDefault(const Constant(VideoDownloadJobStage.enqueue))();
  RealColumn get stageProgress => real().withDefault(const Constant(0.0))();
  IntColumn get priority => integer().withDefault(const Constant(0))();

  /// attemptCount 只在可重试错误时递增；正常轮询/lease claim 不消耗重试预算。
  IntColumn get attemptCount => integer().withDefault(const Constant(0))();
  IntColumn get maxAttempts => integer().withDefault(const Constant(3))();
  IntColumn get nextAttemptAt => integer().nullable()();
  TextColumn get claimedBy => text().nullable()();
  IntColumn get claimExpiresAt => integer().nullable()();
  TextColumn get lastError => text().nullable()();

  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
  IntColumn get completedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => <Column>{jobId};

  @override
  List<String> get customConstraints => <String>[
    "CHECK (job_id != '' AND resource_provider != '' AND "
        "selected_resource_id != '' AND media_kind != '' AND title != '' "
        "AND backend_kind != '' AND fingerprint != '')",
    'CHECK ((metadata_provider IS NULL) = (external_id IS NULL))',
    "CHECK (lifecycle IN ('active', 'needsAttention', 'completed', "
        "'failed', 'cancelled'))",
    "CHECK (stage IN ('enqueue', 'download', 'organize', 'subtitle', "
        "'import', 'scrape'))",
    'CHECK (stage_progress >= 0.0 AND stage_progress <= 1.0)',
    'CHECK (attempt_count >= 0 AND max_attempts > 0)',
    'CHECK (year IS NULL OR year >= 0)',
    'CHECK (season IS NULL OR season >= 0)',
    "CHECK (magnet_uri IS NULL OR magnet_uri LIKE 'magnet:%')",
    'CHECK ((claimed_by IS NULL) = (claim_expires_at IS NULL))',
    "CHECK (claimed_by IS NULL OR lifecycle = 'active')",
  ];
}

abstract final class VideoDownloadJobFileStatus {
  static const String pending = 'pending';
  static const String downloading = 'downloading';
  static const String downloaded = 'downloaded';
  static const String organized = 'organized';
  static const String imported = 'imported';
  static const String skipped = 'skipped';
  static const String failed = 'failed';
}

@DataClassName('VideoDownloadJobFileRow')
@TableIndex(
  name: 'idx_video_download_job_files_job_status',
  columns: {#jobId, #status},
)
class VideoDownloadJobFiles extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get jobId => text().references(
    VideoDownloadJobs,
    #jobId,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get backendFileIndex => integer().nullable()();
  TextColumn get originalRelativePath => text()();
  TextColumn get currentRelativePath => text()();
  TextColumn get targetRelativePath => text().nullable()();
  TextColumn get finalAbsolutePath =>
      text().nullable().map(const StoredPathConverter())();
  TextColumn get kind => text().withDefault(const Constant('other'))();
  IntColumn get season => integer().nullable()();
  IntColumn get episode => integer().nullable()();
  IntColumn get sizeBytes => integer().nullable()();
  BoolColumn get selected => boolean().withDefault(const Constant(true))();
  TextColumn get status =>
      text().withDefault(const Constant(VideoDownloadJobFileStatus.pending))();
  TextColumn get error => text().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => <Set<Column>>[
    <Column>{jobId, originalRelativePath},
    <Column>{jobId, backendFileIndex},
  ];

  @override
  List<String> get customConstraints => <String>[
    "CHECK (original_relative_path != '' AND current_relative_path != '')",
    "CHECK (kind IN ('video', 'subtitle', 'extra', 'other'))",
    "CHECK (status IN ('pending', 'downloading', 'downloaded', "
        "'organized', 'imported', 'skipped', 'failed'))",
    'CHECK (backend_file_index IS NULL OR backend_file_index >= 0)',
    'CHECK (season IS NULL OR season >= 0)',
    'CHECK (episode IS NULL OR episode >= 0)',
    'CHECK (size_bytes IS NULL OR size_bytes >= 0)',
  ];
}

abstract final class VideoDownloadJobSubtitleStatus {
  static const String pending = 'pending';
  static const String resolving = 'resolving';
  static const String staged = 'staged';
  static const String placed = 'placed';
  static const String unavailable = 'unavailable';
  static const String skipped = 'skipped';
  static const String failed = 'failed';
}

@DataClassName('VideoDownloadJobSubtitleRow')
@TableIndex(
  name: 'idx_video_download_job_subtitles_job_status',
  columns: {#jobId, #status},
)
class VideoDownloadJobSubtitles extends Table {
  TextColumn get subtitleId => text()();
  TextColumn get jobId => text().references(
    VideoDownloadJobs,
    #jobId,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get jobFileId => integer().nullable().references(
    VideoDownloadJobFiles,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get provider => text()();
  TextColumn get selectedSubtitleId => text().nullable()();
  TextColumn get language => text().nullable()();
  IntColumn get season => integer().nullable()();
  IntColumn get episode => integer().nullable()();
  TextColumn get originalFileName => text().nullable()();
  TextColumn get stagedPath =>
      text().nullable().map(const StoredPathConverter())();
  TextColumn get finalPath =>
      text().nullable().map(const StoredPathConverter())();
  TextColumn get status => text().withDefault(
    const Constant(VideoDownloadJobSubtitleStatus.pending),
  )();
  TextColumn get error => text().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{subtitleId};

  @override
  List<String> get customConstraints => <String>[
    "CHECK (subtitle_id != '' AND provider != '')",
    "CHECK (status IN ('pending', 'resolving', 'staged', 'placed', "
        "'unavailable', 'skipped', 'failed'))",
    'CHECK (season IS NULL OR season >= 0)',
    'CHECK (episode IS NULL OR episode >= 0)',
  ];
}

@DataClassName('VideoDownloadSubscriptionRow')
@TableIndex(
  name: 'idx_video_download_subscriptions_claim',
  columns: {#enabled, #nextCheckAt, #claimExpiresAt},
)
class VideoDownloadSubscriptions extends Table {
  TextColumn get subscriptionId => text()();
  TextColumn get resourceProvider => text()();
  TextColumn get metadataProvider => text().nullable()();
  TextColumn get externalId => text().nullable()();
  TextColumn get mediaKind => text()();
  TextColumn get discoveryCategory => text().nullable()();
  TextColumn get title => text()();
  IntColumn get year => integer().nullable()();
  IntColumn get season => integer().nullable()();
  TextColumn get coverUrl => text().nullable()();

  /// v94：发现页完整身份快照（同 `video_download_jobs.identity_json`）。订阅
  /// 轮询用它恢复原名/别名做多名字资源搜索兜底。NULL = 旧订阅，走旧行为。
  TextColumn get identityJson => text().nullable()();

  /// searchQuery + filterJson 是来源无关的订阅选择快照；filterJson 禁止放凭据。
  TextColumn get searchQuery => text()();
  TextColumn get filterJson => text().withDefault(const Constant('{}'))();
  TextColumn get mode => text().withDefault(const Constant('ongoing'))();
  IntColumn get startAfterEpisode => integer().nullable()();

  TextColumn get backendKind => text()();
  TextColumn get backendProfileId => text().nullable()();
  TextColumn get fingerprint => text()();
  TextColumn get category => text().nullable()();
  IntColumn get targetSourceId => integer().nullable().references(
    MediaSources,
    #id,
    onDelete: KeyAction.setNull,
  )();
  IntColumn get collectionId => integer().nullable().references(
    MediaCollections,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get organizationPolicy =>
      text().withDefault(const Constant('library'))();
  TextColumn get subtitlePolicy =>
      text().withDefault(const Constant('bestEffort'))();

  /// v185：订阅带的字幕条目钉选（同 `video_download_jobs.subtitle_pin_json`）；订阅派生的
  /// 任务继承它。NULL = 没钉选。
  TextColumn get subtitlePin => text()
      .named('subtitle_pin_json')
      .nullable()
      .map(const VideoDownloadSubtitlePinConverter())();

  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  IntColumn get nextCheckAt => integer().nullable()();
  TextColumn get claimedBy => text().nullable()();
  IntColumn get claimExpiresAt => integer().nullable()();
  IntColumn get retryCount => integer().withDefault(const Constant(0))();
  IntColumn get lastCheckedAt => integer().nullable()();
  IntColumn get lastMatchedAt => integer().nullable()();
  IntColumn get fulfilledAt => integer().nullable()();
  TextColumn get lastError => text().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{subscriptionId};

  @override
  List<String> get customConstraints => <String>[
    "CHECK (subscription_id != '' AND resource_provider != '' AND "
        "media_kind != '' AND title != '' AND search_query != '' AND "
        "backend_kind != '' AND fingerprint != '')",
    'CHECK ((metadata_provider IS NULL) = (external_id IS NULL))',
    "CHECK (mode IN ('oneShot', 'ongoing'))",
    'CHECK (year IS NULL OR year >= 0)',
    'CHECK (season IS NULL OR season >= 0)',
    'CHECK (start_after_episode IS NULL OR start_after_episode >= 0)',
    'CHECK (retry_count >= 0)',
    'CHECK ((claimed_by IS NULL) = (claim_expires_at IS NULL))',
    "CHECK (fulfilled_at IS NULL OR (mode = 'oneShot' AND enabled = 0))",
  ];
}

abstract final class VideoDownloadSubscriptionItemStatus {
  static const String discovered = 'discovered';
  static const String queued = 'queued';
  static const String processed = 'processed';
  static const String skipped = 'skipped';
  static const String failed = 'failed';
}

@DataClassName('VideoDownloadSubscriptionItemRow')
@TableIndex(
  name: 'idx_video_download_subscription_items_job',
  columns: {#jobId},
)
@TableIndex(
  name: 'idx_video_download_subscription_items_state',
  columns: {#subscriptionId, #status, #season, #episode},
)
class VideoDownloadSubscriptionItems extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get subscriptionId => text().references(
    VideoDownloadSubscriptions,
    #subscriptionId,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get logicalItemKey => text()();
  TextColumn get resourceProvider => text()();
  TextColumn get selectedResourceId => text()();
  TextColumn get torrentHash => text().nullable()();
  TextColumn get title => text()();
  IntColumn get season => integer().nullable()();
  IntColumn get episode => integer().nullable()();
  IntColumn get publishedAt => integer().nullable()();
  TextColumn get jobId => text().nullable().references(
    VideoDownloadJobs,
    #jobId,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get status => text().withDefault(
    const Constant(VideoDownloadSubscriptionItemStatus.discovered),
  )();
  TextColumn get error => text().nullable()();
  IntColumn get discoveredAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => <Set<Column>>[
    <Column>{subscriptionId, logicalItemKey},
    <Column>{subscriptionId, resourceProvider, selectedResourceId},
  ];

  @override
  List<String> get customConstraints => <String>[
    "CHECK (logical_item_key != '' AND resource_provider != '' AND "
        "selected_resource_id != '' AND title != '')",
    "CHECK (status IN ('discovered', 'queued', 'processed', 'skipped', "
        "'failed'))",
    'CHECK (season IS NULL OR season >= 0)',
    'CHECK (episode IS NULL OR episode >= 0)',
  ];
}

// ── galgames ────────────────────────────────────────────────────────
/// v55（游戏库对齐 ReinaManager，见 `docs/design/galgame-library-reina-parity.md`）：
/// galgame 游戏库的持久真相源，取代旧的偏好表单一 JSON key `galgame_library`
/// （那份 6 字段列表撑不起元数据、游玩状态与排序筛选）。
///
/// 主键**沿用旧 JSON 的 TEXT id**（添加时刻微秒时间戳字符串），不改成自增 int：
/// 封面文件按 `<documents>/game_covers/<gameId>.<ext>` 命名，换主键类型要连带重命名
/// 磁盘文件，纯粹是自找麻烦且零收益（Never break userspace）。
///
/// 元数据不落这张表的散列，而是走纵表 [GalgameSources]（一游戏多源）+ 本表的
/// [customDataJson] 用户覆盖层，展示值由 `galgame_metadata_merge.dart` 的纯函数
/// 按优先级合并。好处：加一个数据源零 schema 变更。
@DataClassName('GalgameRow')
class Galgames extends Table {
  /// 稳定标识，沿用旧 JSON 的微秒时间戳字符串。封面文件名与之绑定。
  TextColumn get id => text()();

  /// 本地默认显示名（exe 文件名去扩展名）。用户改名走 [customDataJson] 的 `name`，
  /// 不覆盖本列——这样「清空自定义名」能干净地回落到本地默认名。
  TextColumn get name => text()();

  /// 游戏可执行文件绝对路径（hook 注入目标）。
  TextColumn get exePath => text().map(const OptionalStoredPathConverter())();

  /// v88：游戏文本的内容语言（BCP-47），决定 hook 文本浮窗与查词卡用哪条字体链。
  ///
  /// hook 出来的文本没有任何语言声明可读，所以这一列只能由用户指定；null = 未知。
  /// 不要因为「galgame 多半是日文」就默认 ja——那是全局假设，本仓不做这种假设。
  TextColumn get language => text().nullable()();

  /// 工作目录（默认 exe 所在目录）。也是游玩计时判定「候选进程组」的范围依据。
  TextColumn get workdir => text().map(const OptionalStoredPathConverter())();

  /// v56：启动游戏时追加给 exe 的命令行参数，存**用户原样输入的一整行**
  /// （如 `-windowed --save="D:\My Saves"`），空串 = 不带任何参数。
  ///
  /// 刻意不存 `List<String>` 的 JSON：用户的心智模型就是「一行命令行」（从攻略、
  /// Steam 启动项里复制粘贴），存原文才能原样回显、原样再编辑。拆分成 argv 的规则
  /// 由 `parseGameLaunchArguments` 这个纯函数在启动时执行一次，与 Windows
  /// `CommandLineToArgvW` 同规则 —— 存拆分结果反而要多维护一套「拆了再拼回去给用户看」
  /// 的逆变换，且无法无损还原用户写的引号。
  TextColumn get launchArgs => text().withDefault(const Constant(''))();

  /// 该游戏的窗口超分档位（Magpie）。存稳定字符串 'auto' / 'installed_only' / 'off'；
  /// 空串 = 用户没设过，解析层回落到关闭。**每游戏独立**，没有全局开关。
  ///
  /// 与 [launchArgs] 同类：都是「用户为该游戏设的启动期配置」，随游戏行走、
  /// 由启动路径读一次。存稳定字符串而不是枚举 index：加档位不改既有值的含义，
  /// 且脏值/未来值读到时解析层直接回落关闭（不会因为 index 越界崩）。
  TextColumn get upscalingMode => text().withDefault(const Constant(''))();

  /// 该游戏的「日语区域（转区）」档位：`'auto'` / `'on'` / `'off'`（BUG-1477）。
  ///
  /// 空串 = 用户没设过，解析层回落 `off`（见 `galgame_japanese_locale.dart` 的
  /// `kGalDefaultJapaneseLocaleMode`）。**注意这与 v75 落地时的语义相反**：当时
  /// 空串回落 `auto`，2026-09-07 按用户要求改为 `off`——不能在用户没选过的时候
  /// 就替他用 CP932 重新拉起游戏进程。主动选过自动的行落的是字面量 `'auto'`，
  /// 不受影响。
  ///
  /// 与 [upscalingMode] / [launchArgs] 同类，都是「用户为该游戏设的启动期配置」。
  /// 为什么必须每游戏一档而不是全局开关：同一个库里日文原版和汉化版并存，
  /// 汉化版转区会直接闪退，日文原版不转区会乱码，全局值两边都不对。
  TextColumn get japaneseLocaleMode => text().withDefault(const Constant(''))();

  /// 本地封面绝对路径；null = 用默认手柄图标。
  TextColumn get coverPath =>
      text().nullable().map(const StoredPathConverter())();

  /// v187（第 8 批）：[coverPath] 这张封面的来源（[GalgameCoverOrigin]）。手选与自动获取的
  /// 封面同名混放在 `game_covers/<id>.<ext>`，盘上分不出来，来源只能跟着指针记在行上；
  /// 存储页据此放开删除 app 生成的那些。只经 `FushiDatabase.setGalgameCover` 与指针成对写，
  /// NULL = 没有封面，或 v187 之前写下的存量封面（来源没记录，按用户资产只读）。
  TextColumn get coverOrigin => text()
      .named('cover_origin')
      .nullable()
      .map(const GalgameCoverOriginConverter())();

  /// 添加毫秒戳。
  IntColumn get addedAt => integer()();

  /// 游玩状态：0=未设置 / 1=想玩 / 2=玩过 / 3=在玩 / 4=搁置 / 5=弃坑。
  /// 1-5 的数值**故意对齐 Bangumi 收藏 type**，将来做云端收藏同步免一层映射。
  /// 旧数据迁移后一律 0（未设置），行为与旧版一致。
  IntColumn get playStatus => integer().withDefault(const Constant(0))();

  /// 主显示源：'bgm' / 'vndb' / 'mixed' / 'custom'；null = 尚未刮削过。
  TextColumn get primarySource => text().nullable()();

  /// 发行日期（'YYYY-MM-DD'），从元数据上提成列供排序，避免为排序反序列化 JSON。
  TextColumn get releaseDate => text().nullable()();

  /// 用户覆盖层 JSON（name/coverSource/aliases/summary/tags/developer/nsfw/
  /// userRating/userReview）。覆盖语义分两种：标量字段**覆盖**，aliases/tags **并集**。
  TextColumn get customDataJson => text().nullable()();

  /// 手动排序位（预留，M1 不做拖拽排序）。
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();

  /// v115（排行榜「读完时刻」）：[playStatus] 进入 2（玩过）的毫秒戳；null = 不是
  /// 「玩过」，或是 v115 前就已玩过但一条游玩会话都没有（日期未知）。
  ///
  /// 只由 DB 层一处判据维护（`resolveGalgameCompletedAt`，经 `setGalgamePlayStatus`
  /// / `upsertGalgame` 写入）：从非 2 变成 2 时写当前时刻，保持 2 时原值不动，
  /// 离开 2 时清空。调用方不直接写本列。v115 迁移用该游戏最后一次会话的
  /// `end_ms` 回填存量「玩过」。
  IntColumn get completedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// ── galgame_sources ─────────────────────────────────────────────────
/// v55：游戏元数据的**源纵表**（一游戏多源，`(gameId, source)` 复合主键）。
///
/// 为什么是纵表而不是每源两列：加一个数据源（ymgal / dlsite / …）只是多一行
/// `source` 取值，不动 schema、不写迁移。[dataJson] 存该源的完整 draft 快照，
/// [score] / [rank] 在写入时一并上提成普通列，让排序留在 SQL 层。
@DataClassName('GalgameSourceRow')
class GalgameSources extends Table {
  /// 所属游戏。删游戏 cascade 清本表。
  TextColumn get gameId =>
      text().references(Galgames, #id, onDelete: KeyAction.cascade)();

  /// 数据源 key：'bgm' / 'vndb'（未来直接加值，不加列）。
  TextColumn get source => text()();

  /// 外部条目 ID（bgm subject id / vndb 的 'v12345'）。
  TextColumn get externalId => text().nullable()();

  /// 该源完整快照（`GalgameMetadataDraft.toJson()`）。
  TextColumn get dataJson => text()();

  /// 从 draft 上提的评分（0-10 归一后），供 SQL 排序。
  RealColumn get score => real().nullable()();

  /// 从 draft 上提的排名（仅 bgm 有），供 SQL 排序。
  IntColumn get rank => integer().nullable()();

  /// 抓取毫秒戳（判断缓存新旧、决定是否重新刮削）。
  IntColumn get fetchedAt => integer()();

  @override
  Set<Column> get primaryKey => {gameId, source};
}

// ── galgame_sessions ────────────────────────────────────────────────
/// v55：游玩会话**事实表**，一次启动一行。由 `galgame_play_tracker.dart` 的
/// 前台窗口 + 候选进程组计时器写入。
///
/// 这张表存在的理由是修一个真实缺陷：旧实现把游玩时长记在通用 `activity_events`
/// 上、且由 **hook 抓到的文本行**驱动——没抓到文本就完全不计时（未适配引擎、
/// 纯语音场景、hook 失败全部丢账）。改为按进程计时后时长与 hook 解耦。
///
/// **刻意不建统计投影表**：上游 ReinaManager 有一张 `game_statistics` 投影，代价是
/// 「投影与事实表不一致」的一整类 bug（它为此写了增量更新 + 校验失败全量重算的兜底）。
/// 单机游戏库规模是几百游戏 × 几千会话，直接 GROUP BY 聚合即可，一次消掉整类问题。
@DataClassName('GalgameSessionRow')
@TableIndex(
  name: 'idx_galgame_sessions_profile_date',
  columns: {#profileId, #dateKey},
)
class GalgameSessions extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// 所属游戏（`galgames.id`）。自 v113 起是**逻辑外键**：从库移除游戏不再
  /// cascade 清本表——会话是用户攒下的游玩时长，只有删除框勾了「同时删除统计数据」
  /// （`deleteGameStatisticsForId`）或统计页显式删除时才删。游戏移除后会话成为孤儿，
  /// 靠 [gameTitle] 快照继续在统计页显示名字。
  TextColumn get gameId => text()();

  /// 会话起始毫秒戳。
  IntColumn get startMs => integer()();

  /// 会话结束毫秒戳。
  IntColumn get endMs => integer()();

  /// 计入时长（**秒**）。playtime 模式 = 前台活跃秒数；elapsed 模式 = 墙钟秒数。
  /// 上游存分钟，这里存秒——格式化是 UI 层的事，事实表不该先损失精度。
  IntColumn get durationSeconds => integer()();

  /// 冗余的按天分组键（'YYYY-MM-DD'，[endMs] 所属的统计日，由 DAO 按
  /// `statDateKeyOf` 派生、调用方不传；BUG-5700 前的存量行是日历日），
  /// 与其它统计表 dateKey 同源，避免读取端为分组反算。
  TextColumn get dateKey => text()();

  /// v105：产生本次游玩时激活的 Profile（`profiles.id`；0 = 库里还没有 Profile
  /// 时写下的行，只在纯 DB 测试里出现）。统计按 Profile 隔离的分区键，与
  /// [StudySegments.profileId] 同律；写入时由 DAO 从 `active_profile_id` 偏好盖戳。
  IntColumn get profileId => integer().withDefault(const Constant(0))();

  /// v113：游戏被从库移除时快照下的显示名（`deleteGalgame` 同事务写入）。游戏还在库
  /// 里时恒为空串、读取端一律以库内当前显示名为准；游戏移除后 [gameId] 反查不到
  /// 行，统计页 / 会话流靠它显示名字而不是裸 id。
  TextColumn get gameTitle => text().withDefault(const Constant(''))();

  /// v189（反馈 9NDvo0LHas）：这次游玩从哪来，解读只经 [StudyEntryOrigin.of]，与
  /// [StudySegments.deviceId] 同律。空串 = 计时器记下的；`manual:<id>` = 统计中心手动
  /// 补记的，同一次补记的字数段带同一个值。游玩会话不出本机，不记真实设备 id。
  TextColumn get deviceId => text().withDefault(const Constant(''))();
}

// ── study_segments ──────────────────────────────────────────────────
/// v92（统计域根本性重构）：学习时长 / 字数 / 页数的**唯一事实表**。
///
/// 此前同一段学习被并行写进 `reading_statistics` / `video_watch_statistics`（日聚合）、
/// `reading_hourly_logs` / `video_hourly_logs`（小时桶）、`activity_events`（session
/// 行）三种投影，全部 `+=` 累加、无任何幂等键——任何写入路径 flush 两次（dispose 与
/// 进程退出并发、生命周期抖动、hot restart）日汇总就永久翻倍，且身份用 title
/// （同名书 / 裸集号 `S01E01` 跨作品互串）。本表照 [GalgameSessions] 的模式重做：
/// 一段一行、按稳定媒体身份键控、**绝对值 upsert**。
///
/// 写法只有一种：[FushiDatabase.upsertStudySegment] —— `INSERT ... ON CONFLICT(uid)
/// DO UPDATE` 写**绝对值**。写入方持有自己当前打开段的内存累计器，每个 tick 把绝对值
/// 写回同一 [uid]；重复 flush = 同值覆盖 = no-op，重复计数在数据结构上不可能。
///
/// 段不跨本地小时边界（写入方在边界换新 uid），故 [dateKey] / [hour] 精确，小时图与
/// 日总量从同一批行派生、永不打架。一个 3 小时 session ≈ 3~4 行，年级数据千行量级，
/// 读取端直接 GROUP BY。
///
/// 旧四张投影表**冻结为 legacy**：v92 起本地写入面永不再写（守卫测试钉死），读取侧
/// 把 legacy 行（v92 前日期）与本表并集（时间上不相交，零合成零双计）。不迁移旧数据：
/// 日汇总行没 hour、小时行没 title，任何合成都得丢一维或双计。
@DataClassName('StudySegmentRow')
@TableIndex(
  name: 'idx_study_segments_profile_date',
  columns: {#profileId, #dateKey},
)
@TableIndex.sql(
  'CREATE INDEX idx_study_segments_profile_lookups ON study_segments (profile_id, media_key) WHERE lookups > 0',
)
@TableIndex(
  name: 'idx_study_segments_profile_media',
  columns: {#profileId, #mediaKind, #mediaKey, #title},
)
class StudySegments extends Table {
  /// 写入方生成的幂等键（32 位 hex，见 [FushiDatabase.newStudySegmentUid]）。
  TextColumn get uid => text()();

  /// 产生本段的设备（`sync_device_id` 偏好，见 [FushiDatabase.getOrCreateStudyDeviceId]）。
  /// 同步 v2 按 (uid) 并集时它是 provenance，不进任何合并判据。文件导入 / 手动补记的段
  /// 在这里写来源身份而不是设备 id，解读只经 [StudyEntryOrigin.of]。
  TextColumn get deviceId => text()();

  /// 'book' | 'video' | 'game'（[ActivityMediaKind.dbValue] 同值域）。
  TextColumn get mediaKind => text()();

  /// 稳定媒体身份：书=bookKey，视频=bookUid，游戏=galgames.id。**永不用 title**。
  TextColumn get mediaKey => text()();

  /// 写入面：'epub' | 'pdf' | 'manga'（[BookFormat.dbValue]），非书面 ''。
  TextColumn get format => text().withDefault(const Constant(''))();

  /// 展示快照：库表 join 不到（媒体已删）时回退显示，不参与任何分组。
  TextColumn get title => text()();

  /// 段起始 / 结束毫秒戳。[endAt] 随 tick 前进；`endAt - startAt >= durationMs`。
  IntColumn get startAt => integer()();
  IntColumn get endAt => integer()();

  /// [startAt] 的本地 `yyyy-MM-dd` 与小时（段不跨小时边界，故两者精确）。
  TextColumn get dateKey => text()();
  IntColumn get hour => integer()();

  /// 活跃时长（毫秒，已过前台 / 播放态 / 空闲 / 断档守卫）。
  IntColumn get durationMs => integer().withDefault(const Constant(0))();

  /// 字数（书 / 漫画 OCR = 实义字符；视频 = 字幕字符；游戏 = hook 文本）。
  IntColumn get chars => integer().withDefault(const Constant(0))();

  /// 页数（漫画 / PDF；EPUB 恒 0）。
  IntColumn get pages => integer().withDefault(const Constant(0))();

  /// v178（拍板台 4KOWK3c2mn 方案 b）：本段时间里**在这个媒体上**的查词次数。
  ///
  /// 查词发生时本媒体的 [StudySegments] 时钟在跑，就记进当前段（与字数同一行、同一
  /// uid、同一次绝对值写）；这样查词与字数 / 时长同一小时粒度，编辑会话改日期时随段
  /// 一起平移，删会话 / 按天删时随段写零，同步走段的 uid LWW（可传播「挪动」，
  /// `lookup_mining_counters` 的 MAX-union 做不到）。时钟没在跑（手动暂停 / 别的进程 /
  /// 无书查词）的查词仍记按天的 `lookup_mining_counters`，存量按天数据不动。
  /// 读取面经 `FushiDatabase.getStudySegmentLookupCounters` 聚合成与计数表同形的行，
  /// 两份相加（两处互斥写入，不双计）。0 = 这段没有查词（存量段一律 0）。
  IntColumn get lookups => integer().withDefault(const Constant(0))();

  /// 最后写入毫秒戳：同步 v2 同 uid 取大者（LWW），墓碑仲裁用它与 deletedAt 比。
  IntColumn get updatedAt => integer()();

  /// v105（统计按 Profile 隔离）：开段时激活的 Profile（`profiles.id`）。
  ///
  /// 分区键：读取面（`loadStatFacts` / 最近观看 / 删除 / 清空）一律只看当前激活
  /// Profile 的行，各 Profile 之间互不可见。**只在插入时盖戳、冲突更新不改**——
  /// 段的归属在它开始那一刻就定了，中途切 Profile 不把已开的段挪走（下一段自然
  /// 归新 Profile）。写入方（StudyClock / galgame hook）不用知道 Profile：缺席时
  /// DAO 从 `active_profile_id` 偏好解析（[FushiDatabase.resolveActiveProfileId]）。
  /// 0 = 库里还没有 Profile（只在纯 DB 测试里出现；app 启动即 ensureDefaultProfile）。
  ///
  /// 不做 FK：删 Profile 不 cascade 删历史（同步对端可能还持有这些段，本机静默
  /// 消失又回灌是最坏形态），行留着、对任何 Profile 都不可见即可。同步 wire 不
  /// 传本机自增 id，传 Profile **名字**（`profileName`），对端按名字落到自己的
  /// 同名 Profile。
  IntColumn get profileId => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {uid};
}

// ── study_segment_tombstones ────────────────────────────────────────
/// v92：按**媒体身份**的统计删除墓碑，取代按 (title, sourceType) 的
/// [StatisticsTombstones]（那张只为 legacy 表的 title 粒度 wire 服务，冻结）。
///
/// 删某媒体统计 = 删其全部 [StudySegments] + 立本碑。仲裁（BUG-2214 / BUG-2220）：
/// 段 `startAt < deletedAt` → 被压制（同步 / 备份里的旧段不复活）；`startAt >= deletedAt`
/// 的段（删后又读）照常存活。**碑永不退场**、时间戳只增不减——旧口径「段
/// `updatedAt > deletedAt` 则段胜」已废：同步回写会刷新 `updatedAt`，让删掉的旧段
/// 借道复活。真实实现见 `database_statistics.part.dart` 的 `_isStudySegmentTombstoned`
/// 与 `aggregate_merge_service.dart`。
///
/// 自 v105 起碑也按 Profile 分区（主键加 [profileId]，重建表）——A Profile 删某书
/// 统计，不能把 B Profile 同一本书的历史一起压死；同步落地时只压制**同 Profile**
/// 的段。
@DataClassName('StudySegmentTombstoneRow')
class StudySegmentTombstones extends Table {
  /// 立碑时的 Profile（`profiles.id`），语义同 [StudySegments.profileId]。
  IntColumn get profileId => integer().withDefault(const Constant(0))();
  TextColumn get mediaKind => text()();
  TextColumn get mediaKey => text()();
  IntColumn get deletedAt => integer()();

  @override
  Set<Column> get primaryKey => {profileId, mediaKind, mediaKey};
}

// （v79：galgame_tag_mappings 已并入 [TagAssignments]。与游戏**元数据标签**
// （bgm/vndb 刮削字符串，存 [GalgameSources].dataJson + [Galgames].customDataJson）
// 仍是两条正交轴，刻意不合并：元数据标签是外部事实、动辄上百个且随刮削变动，
// 塞进用户标签池会污染书/视频共享的那份手工标签。游戏用户标签经互联标签同步
// 跨端（游戏跨端身份见 fushi_engine 的 GameIdentityIndex）；
// 备份合并导入自 `BackupCategory.games` 起经游戏身份映射（同 id / 刮削身份 /
// exe 路径）落到本机游戏行上，见 backup_merge_engine.dart 的 `_buildGameIdMap`。）

// ── manga_extension_stores ──────────────────────────────────────────
/// v65：用户自行添加的 Mihon 扩展仓库。Fushi 不预置第三方仓库。
/// （本迁移在 PR 分支上先后写作 v63 / v64，两次都与 develop 已落地的迁移撞号，
///  最终顺延到 v65；见 database.dart 的 `if (from < 65)` 块。）
@DataClassName('MangaExtensionStoreRow')
class MangaExtensionStores extends Table {
  /// 仓库入口 URL 同时是稳定身份；更新时 URL 不随仓库显示名变化。
  TextColumn get indexUrl => text()();
  TextColumn get name => text()();
  TextColumn get badgeLabel => text().nullable()();
  TextColumn get signingKey => text().nullable()();
  TextColumn get contactJson => text().nullable()();
  TextColumn get format => text()();
  TextColumn get extensionListUrl => text().nullable()();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  TextColumn get etag => text().nullable()();
  TextColumn get lastModified => text().nullable()();
  IntColumn get lastSyncAt => integer().nullable()();
  TextColumn get lastError => text().nullable()();

  /// v107：仓库承载的扩展媒体种类，`'manga'`（Mihon 漫画扩展）| `'anime'`
  /// （Aniyomi 视频扩展）。两个生态的索引格式同源、宿主运行时同一个，只有扩展
  /// APK 的 manifest feature 与源接口不同，所以共用三张表按本列分片，而不是
  /// 复制一套 `video_*` 表。存量行全部是漫画，默认值即历史事实。
  TextColumn get mediaKind => text().withDefault(const Constant('manga'))();

  @override
  Set<Column> get primaryKey => {indexUrl};
}

// ── manga_extensions ────────────────────────────────────────────────
/// 已安装的私有 Mihon 扩展。APK 只放应用私有目录，本表保存相对路径与校验身份。
@DataClassName('MangaExtensionRow')
class MangaExtensions extends Table {
  TextColumn get packageName => text()();
  TextColumn get storeUrl => text().nullable()();
  TextColumn get name => text()();
  IntColumn get versionCode => integer()();
  TextColumn get versionName => text()();
  TextColumn get libVersion => text()();
  TextColumn get language => text()();
  IntColumn get contentWarning => integer().withDefault(const Constant(0))();
  TextColumn get apkPath => text()();
  TextColumn get apkSha256 => text()();
  TextColumn get signerSha256 => text()();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  IntColumn get installedAt => integer()();

  /// v107：`'manga'` | `'anime'`，安装时由 APK manifest feature 判定
  /// （`tachiyomi.extension` / `tachiyomi.animeextension`）；见
  /// [MangaExtensionStores.mediaKind]。
  TextColumn get mediaKind => text().withDefault(const Constant('manga'))();

  @override
  Set<Column> get primaryKey => {packageName};
}

// ── manga_online_sources ────────────────────────────────────────────
/// 一个扩展可以通过 SourceFactory 暴露多个来源，故按 packageName + sourceId 复合键。
@DataClassName('MangaOnlineSourceRow')
class MangaOnlineSources extends Table {
  TextColumn get extensionPackage => text()();

  /// Mihon 的 Long ID 以十进制字符串保存，避免跨 MethodChannel/JSON 精度损失。
  TextColumn get sourceId => text()();
  TextColumn get name => text()();
  TextColumn get language => text()();
  TextColumn get baseUrl => text().withDefault(const Constant(''))();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  BoolColumn get pinned => boolean().withDefault(const Constant(false))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();

  /// v107：`'manga'` | `'anime'`，冗余自所属扩展行，让「列出全部视频源」不必
  /// 联表；见 [MangaExtensionStores.mediaKind]。
  TextColumn get mediaKind => text().withDefault(const Constant('manga'))();

  @override
  Set<Column> get primaryKey => {extensionPackage, sourceId};
}

// ── manga_source_preferences ────────────────────────────────────────
/// 来源偏好的平台无关快照。Cookie/请求头不进本表，也禁止写日志。
@DataClassName('MangaSourcePreferenceRow')
class MangaSourcePreferences extends Table {
  TextColumn get extensionPackage => text()();
  TextColumn get sourceId => text()();
  TextColumn get preferenceKey => text()();
  TextColumn get preferenceType => text()();
  TextColumn get valueJson => text()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => {extensionPackage, sourceId, preferenceKey};
}

// ── manga_trusted_signers ───────────────────────────────────────────
/// 用户明确确认过的扩展签名证书 SHA-256；首次安装和换签都必须经过信任门。
@DataClassName('MangaTrustedSignerRow')
class MangaTrustedSigners extends Table {
  TextColumn get fingerprint => text()();
  TextColumn get label => text()();
  TextColumn get origin => text()();
  IntColumn get trustedAt => integer()();

  @override
  Set<Column> get primaryKey => {fingerprint};
}

// ── manga_chapter_states ────────────────────────────────────────────
/// 在线漫画的**每章**阅读状态。
///
/// 为什么必须是独立一张表：`ReaderPositions.bookUid` 是 `unique()`——一本书恒一
/// 条位置。在线漫画一本书下有几十上百章，那一条位置只能表达「当前章读到第几
/// 页」，于是换章时只能把它清零（v88 前 `MihonLibraryService.selectChapter` 正是
/// 这么做的），上一章的位置永久丢失，也无从知道哪些章读过。
///
/// 本表把「章」升成一等实体，同时解决三件事：
/// - **已读标记**：`readAt != null` = 这章读完了（作品页章节列表据此分实心/空心）。
/// - **换章不丢进度**：切回旧章时从 `lastPage` 恢复，不再归零。
/// - **继续阅读**：作品页据 `updatedAt` 最大的一条决定「继续阅读」落到哪章哪页。
///
/// 身份用 `(bookUid, chapterKey)`：`bookUid` 对齐 v82 起的书稳定身份（与
/// `ReaderPositions` 同族，改名不丢位置）；`chapterKey` 是**源内**章节身份
/// （Mihon = `chapter.url`，Aidoku = `chapter['key']`）。源刷新后章节顺序和索引
/// 都可能变，但 key 稳定——所以这里刻意不存 index。
///
/// 刻意无 FK：与 `ReaderPositions` 同样跨书族，孤儿防线在应用层
/// （`deleteEpubBook` 显式清理）。
@DataClassName('MangaChapterStateRow')
class MangaChapterStates extends Table {
  /// 书稳定身份，= `EpubBooks.uid`（与 `ReaderPositions.bookUid` 同一族）。
  TextColumn get bookUid => text()();

  /// 源内章节身份。Mihon = `chapter.url`；Aidoku = `chapter['key']`。
  TextColumn get chapterKey => text()();

  /// 该章读到的 0-based 页码。
  IntColumn get lastPage => integer().withDefault(const Constant(0))();

  /// webtoon 页内分数（千分比 0..1000），与 `ReaderPositions.charOffset` 同编码；翻页 0。
  /// -1 = 「重置 / 回到开头」标记，只由重置（单章作品写重置位置）与标未读写——单章作品
  /// 那一章投影成书级进度后，书架按「第 0 页 + -1」认重置（`isPageBasedResetPosition`）。
  /// v182 及以前这里的 -1 是「无精确偏移」，v183 的 `l1/manga` 把单章作品的收成 0。
  /// 列缺省 -1 是旧 schema 冻结的，写口一律显式传值（`saveMangaChapterState` 缺省 0）。
  IntColumn get lastFraction => integer().withDefault(const Constant(-1))();

  /// 该章总页数；拉过页表才知道，未知为 NULL。
  IntColumn get pageCount => integer().nullable()();

  /// 读完时刻（毫秒）。NULL = 未读完（可能读了一部分，看 [lastPage]）。
  IntColumn get readAt => integer().nullable()();

  /// 最后一次改动这一行的时刻（毫秒）：章状态 LWW（互联 / 备份合并）与「继续阅读」选章的
  /// 依据。阅读器之外的状态维护（作品页标为已读 / 未读、Kavita 对账）也刷新它。
  IntColumn get updatedAt => integer()();

  /// 最后一次在阅读器里看这一章的时刻（毫秒，v183）；NULL = 没在阅读器里看过。
  ///
  /// 书的「最近阅读」（`getBookLastReadAt`）只认它与 [readAt]，不认 [updatedAt]：v182 的
  /// 漫画最近阅读来自阅读器每翻一页写一次的书级 `reader_positions` 行，标为未读、Kavita
  /// 对账不会把书顶到最近阅读前面；v183 去掉那份行后，阅读时刻落在这一列上（拍板
  /// review-b3-l1-manga-recency）。只由阅读器（`MangaProgressStore.saveChapter`、单章作品
  /// 的书级进度写口）写此刻；互联 / 备份把对端的这一列与本机的取大落地（本机看过就是看过）；
  /// 其余写口沿用旧值。
  IntColumn get viewedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => {bookUid, chapterKey};
}

// ── video_file_specs ──────────────────────────────────────────────────
/// 本地视频文件的技术规格探测缓存（schema v95）。
///
/// 库页卡片与作品详情页要标注清晰度 / HDR / 编码 / 音轨，而这些事实此前**在库里一个
/// 字节都没有**——`VideoBooks` 连 duration 列都没有，规格只在播放时活在 mpv 的内存里
/// （`video_hdr_output.dart` 的 HDR 判据），播完即丢。列表要显示就必须能在**不播放**的
/// 前提下拿到，于是有了这张表。
///
/// **身份键是文件路径，不是 bookUid**，这是本表唯一重要的设计决定：一个 `VideoBooks`
/// 行可能是多集播放列表（`playlist_json` 里若干条路径），各集的分辨率/音轨完全可以不同。
/// 把规格挂到 book 上，多集就只剩一份规格，必然是错的；挂到文件上，单文件与多集走同一
/// 条路径，不需要为「这本书是不是播放列表」写任何分支。
///
/// **纯缓存，可随时重建**：所有列都能由 ffprobe 从文件本身重新探出来。因此
/// - 探测失败不写行（宁可下次重试，不缓存一个空壳）；
/// - 文件大小或修改时刻变了就重探（用户换了个片源、补了音轨）；
/// - [probeVersion] 变了也重探（探测器扩了字段集，旧行的新字段是空的）。
///
/// 设备本地：路径与探测结果都只对本机有意义，不进备份/同步（与 `video_download_jobs`
/// 同列于 backup 的 device-local 清单）。
@DataClassName('VideoFileSpecRow')
class VideoFileSpecs extends Table {
  /// 视频文件绝对路径 = 身份。与 `VideoBooks.videoPath` 同语义（数据根内副本 / 用户
  /// 原位外部文件两态；流 URL 不入本表——探的是本地文件）。
  TextColumn get filePath => text().map(const StoredPathConverter())();

  /// 探测当时的文件大小（字节）。失效判据之一。
  IntColumn get fileSizeBytes => integer()();

  /// 探测当时的文件修改时刻（毫秒）。失效判据之一。
  IntColumn get fileModifiedAt => integer()();

  /// 本行写入时刻（毫秒）。
  IntColumn get probedAt => integer()();

  /// 探测器字段集版本（`kVideoProbeFieldSetVersion`）。失效判据之一。
  IntColumn get probeVersion => integer()();

  /// 容器时长（毫秒）。探不到为 NULL。
  IntColumn get durationMs => integer().nullable()();

  /// 容器平均码率（bit/s）。展示码率通常只能用它——mkv 不给流级码率。
  IntColumn get containerBitrate => integer().nullable()();

  /// ffprobe `codec_name`，如 `h264` / `hevc` / `av1`。
  TextColumn get videoCodec => text().nullable()();

  IntColumn get width => integer().nullable()();
  IntColumn get height => integer().nullable()();

  /// 如 `yuv420p10le`。色深主要由它推出（10-bit HEVC 不给 bits_per_raw_sample）。
  TextColumn get pixelFormat => text().nullable()();

  /// 每分量位深（8 / 10 / 12）。
  IntColumn get bitDepth => integer().nullable()();

  /// 帧率 ×1000（23.976fps → 23976）。整数存储避免浮点比较误差。
  IntColumn get frameRateMilli => integer().nullable()();

  /// 视频流码率（bit/s）。mkv 通常没有，见 [containerBitrate]。
  IntColumn get videoBitrate => integer().nullable()();

  /// ffprobe 原样的色彩标签。**不存归一后的「是不是 HDR」**：那是派生值，
  /// 判据收口在 `video_dynamic_range.dart`，存派生值等于把同一事实放两处，
  /// 判据一改这里就成了过期副本。
  TextColumn get colorPrimaries => text().nullable()();
  TextColumn get colorTransfer => text().nullable()();
  TextColumn get colorSpace => text().nullable()();

  /// 音轨数组 JSON（编码/声道/语言/标题/default·forced·comment 标志）。
  TextColumn get audioTracksJson => text().withDefault(const Constant('[]'))();

  /// 内封字幕轨数组 JSON。
  TextColumn get subtitleTracksJson =>
      text().withDefault(const Constant('[]'))();

  @override
  Set<Column> get primaryKey => {filePath};
}

// ── update_feed_entries ─────────────────────────────────────────────
/// v101：全应用**统一的更新事件流**。番剧新集、漫画新章、漫画扩展新版本、
/// Fushi 自身新版本，四个域投递到同一张表，UI 只消费这一处。
///
/// 为什么必须是一张表而不是四套提醒：在此之前「有更新」这个事实散在四个互不
/// 知情的地方——番剧靠首页一行现算（`video_subscription_updates.dart`）、扩展靠
/// 打开扩展页现算（`mihon_extensions_page.dart`）、app 版本靠 `UpdateChecker`
/// 自己弹窗、在线漫画**根本不存在**这个概念（刷新直接覆盖章节列表，旧集合丢掉）。
/// 四份各自为政的判据意味着红点、通知、已读状态都要写四遍，且永远对不齐。
///
/// 身份 [entryId] = `'<kind>|<targetKey>'`，由投递方拼好（见 `UpdateFeedKind`）。
/// 投递是 upsert 且**不覆盖 [seenAt]**，所以同一集/同一章重复发现不会让已读的
/// 条目重新变红——幂等性靠主键本身，而不是靠投递方先查一次再决定写不写。
///
/// 设备本地表（同列于 backup 的 device-local 清单）：条目由每台设备自己发现，不进备份、
/// 条目本身也不同步。跨设备同步的只有「看过 / 清掉了」这个状态（反馈 Zb7o3jYFLb）：它按
/// 与设备无关的通知标识另记一本账，经清单类同步交换后投影回本表的 [seenAt] / 删行
/// （引擎 `updates/notice_state_ledger.dart`、`sync/notice_state_sync.dart`）。
@DataClassName('UpdateFeedEntryRow')
// v102 起升级路径一直有这两条，新装库此前漏建（F8 声明化时由新装 / 升级等价守卫查出）。
@TableIndex(name: 'idx_update_feed_kind_seen', columns: {#kind, #seenAt})
@TableIndex(name: 'idx_update_feed_discovered', columns: {#discoveredAt})
class UpdateFeedEntries extends Table {
  /// `'<kind>|<targetKey>'`。
  TextColumn get entryId => text()();

  /// 域，取 `UpdateFeedKind.dbValue`（videoEpisode / mangaChapter /
  /// mangaExtension / appRelease）。开关按域过滤、UI 按域分组都读它。
  TextColumn get kind => text()();

  /// 域内身份（只在本机稳定）。番剧 = `'<合集id>|<视频 uid>'`；漫画章 = `'<bookUid>|<chapterKey>'`；
  /// 扩展 = `'<pkgName>|<versionCode>'`；app = 版本串。带版本/集号是**刻意**的：
  /// 同一作品的下一集是另一条事件，不该复用上一条的已读状态。
  TextColumn get targetKey => text()();

  /// 主标题（作品名）。落成快照而不是每次 join 回源表：源行可能已被删除
  /// （取消订阅、移出书架），而「这条提醒说过什么」不该因此变成空白。
  TextColumn get title => text()();

  /// 副标题（第几集 / 章名 / 版本号）。无则 NULL。
  TextColumn get subtitle => text().nullable()();

  /// 跳转所需的身份 JSON（合集 id、bookUid、chapterKey、release 页地址等）。
  /// **不含本地文件路径**，故不参与数据根重定位（见 `kPathRebaseColumns` 登记）。
  TextColumn get detailJson => text().nullable()();

  /// 发现时刻（毫秒）。列表倒序、通知节流都读它。
  IntColumn get discoveredAt => integer()();

  /// 用户看见的时刻（毫秒）。NULL = 未读，红点只数它。
  IntColumn get seenAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => {entryId};
}

/// 漫画章节下载任务的种类值域（`manga_download_jobs.kind`）。
abstract final class MangaDownloadJobKind {
  /// 在线来源（Mihon / Aidoku / 互联）的单章。
  static const String chapter = 'chapter';

  /// mokuro.moe 整卷（替代原内存队列 `MokuroMoeDownloadQueue`）。
  static const String mokuroVolume = 'mokuro_volume';
}

/// 漫画下载任务状态值域（`manga_download_jobs.status`）。
abstract final class MangaDownloadJobStatus {
  static const String queued = 'queued';
  static const String running = 'running';
  static const String done = 'done';
  static const String failed = 'failed';
  static const String cancelled = 'cancelled';

  /// 用户暂停：已落地的页 / `.part` 原样保留，worker 不领取；恢复回 `queued`
  /// 后从磁盘现状续跑（与 `cancelled` 不同，取消会删半成品）。跨进程重启保持。
  static const String paused = 'paused';
}

/// 漫画章节 / mokuro 卷的下载任务队列（schema v103，device-local；v155 状态值域加
/// `paused`）。
///
/// 设计稿 `docs/specs/2026-09-12-manga-download-first-design.md` §2.2。
/// 在线漫画改成「先下载再读」后，每个待下载的章（或 mokuro.moe 卷）在这里占
/// 一行；单 worker 按 `(status, created_at)` 串行取任务，进程死亡后 `running`
/// 行由 `resetRunningMangaDownloadJobs` 复位回 `queued` 续跑。
///
/// **不复用 `video_download_jobs`**：那张表的 CHECK 强制 magnet / backend /
/// fingerprint 非空、stage 限 torrent 六段，塞章节任务要造假值。
///
/// 设备本地表（同列于 backup 的 device-local 清单、merge 跳过清单）：任务对应的
/// 是本机磁盘上的章目录，另一台设备既没有这份半成品也不该替它续跑。
/// 无路径列：章目录由消费方按 `(bookKey, chapterKey)` 在当前数据根下解析，
/// 见 `kPathRebaseColumns` 的登记。
@DataClassName('MangaDownloadJobRow')
@TableIndex(
  name: 'idx_manga_download_jobs_identity',
  columns: {#kind, #bookKey, #chapterKey},
  unique: true,
)
@TableIndex(
  name: 'idx_manga_download_jobs_status_created',
  columns: {#status, #createdAt},
)
class MangaDownloadJobs extends Table {
  /// 调用方生成的稳定任务 id：`sha256(kind NUL bookKey NUL chapterKey)[:32]`，
  /// 同章重复入队幂等；不能用自增 id 充当跨崩溃幂等键。
  TextColumn get jobId => text()();

  /// 取 [MangaDownloadJobKind]。
  TextColumn get kind => text()();

  /// 在线条目 bookKey；mokuro 卷为 `mokuro:<seriesName>`。
  TextColumn get bookKey => text()();

  /// 章 key；mokuro 卷为卷名。
  TextColumn get chapterKey => text()();

  /// `mihon` / `aidoku` / `interconnect` / `mokuro_moe`。
  TextColumn get runtime => text()();

  /// 展示用作品名 / 章名。落快照而不是 join 回源表：源条目可能已被移出书架。
  TextColumn get title => text()();
  TextColumn get chapterTitle => text()();

  /// 取 [MangaDownloadJobStatus]。
  TextColumn get status =>
      text().withDefault(const Constant(MangaDownloadJobStatus.queued))();

  IntColumn get pagesDone => integer().withDefault(const Constant(0))();
  IntColumn get pagesTotal => integer().withDefault(const Constant(0))();

  /// 自动重试次数（退避 2s/8s/20s，与 mokuro 队列既有语义一致）。
  IntColumn get attemptCount => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();

  /// 完成后自动起 OCR（Google Lens 引擎除外——它需要用户逐次同意）。
  BoolColumn get autoOcr => boolean().withDefault(const Constant(false))();

  /// 时刻列均为毫秒。
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
  IntColumn get completedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => <Column>{jobId};

  @override
  List<String> get customConstraints => <String>[
    "CHECK (job_id != '' AND book_key != '' AND chapter_key != '' "
        "AND runtime != '')",
    "CHECK (kind IN ('chapter', 'mokuro_volume'))",
    "CHECK (status IN ('queued', 'running', 'done', 'failed', "
        "'cancelled', 'paused'))",
    'CHECK (pages_done >= 0 AND pages_total >= 0 '
        'AND pages_done <= pages_total)',
    'CHECK (attempt_count >= 0)',
  ];
}

/// v104：合集域远端书键与实际导入 UID 的持久一对一关系。
/// uid 父表索引是 partial，不能作为 SQLite FK；deleteEpubBook 显式级联。
@DataClassName('CollectionBookAliasRow')
class CollectionBookAliases extends Table {
  TextColumn get localUid => text()();
  TextColumn get remoteKey => text().unique()();

  @override
  Set<Column> get primaryKey => {localUid};
}

/// v106：AniDB 文件级身份——ED2K 哈希识别的持久结果（对齐 Shoko 的
/// `CrossRef_File_Episode` / `StoredReleaseInfo`：键是 `(ed2k, file_size)`，
/// 文件路径只是可变的附属）。
///
/// 一行 = 「这份内容在 AniDB 是哪个文件 / 哪部作品 / 哪一集」。`anidb_file_id`
/// 为空表示 AniDB 尚未收录该哈希（FILE 回 320），`resolved_at` 记下查询时刻供
/// 到期复查；不为空的行是花了真实 UDP 配额换来的身份，刮削时先查这张表、
/// 命中就不再哈希也不再发 FILE。`file_path` + `file_size` + `file_modified_at`
/// 三者相同即视为同一份内容，免重算哈希（Shoko 的 `FileNameHash`）；文件搬家
/// 后按哈希反查仍能命中。作品/分集的 AniDB 原生标题随行保存：没有 MAL/TMDB
/// 映射时它们是标题搜索的候选，且不必再发一次 FILE 才拿得到。
@DataClassName('AnidbFileIdentityRow')
@TableIndex(name: 'idx_anidb_file_identities_anime', columns: {#anidbAnimeId})
@TableIndex(
  name: 'idx_anidb_file_identities_path',
  columns: {#filePath, #fileSize},
)
class AnidbFileIdentities extends Table {
  TextColumn get ed2k => text()();
  IntColumn get fileSize => integer()();
  IntColumn get anidbFileId => integer().nullable()();
  IntColumn get anidbAnimeId => integer().nullable()();
  IntColumn get anidbEpisodeId => integer().nullable()();
  TextColumn get episodeNumber => text().withDefault(const Constant(''))();
  TextColumn get romajiTitle => text().withDefault(const Constant(''))();
  TextColumn get kanjiTitle => text().withDefault(const Constant(''))();
  TextColumn get englishTitle => text().withDefault(const Constant(''))();
  TextColumn get episodeTitle => text().withDefault(const Constant(''))();
  TextColumn get episodeRomajiTitle => text().withDefault(const Constant(''))();
  TextColumn get episodeKanjiTitle => text().withDefault(const Constant(''))();
  TextColumn get filePath =>
      text().nullable().map(const StoredPathConverter())();
  IntColumn get fileModifiedAt => integer().nullable()();

  /// v108：AniDB FILE 回 320「未收录」的连续复查次数，对齐 Shoko
  /// `MaxAutoScanAttemptsPerFile`；识别成功时归零。
  IntColumn get missAttempts => integer().withDefault(const Constant(0))();

  /// v109：AniDB 集播出日（UDP `EPISODE` 的 `aired`，UTC 零点毫秒）。Shoko
  /// `MatchAnidbToTmdbEpisodes` 第一评级 DateAndTitle 的输入；null = 尚未取到
  /// （存量行 / EPISODE 未答），下次 sweep 补问。
  IntColumn get episodeAiredAt => integer().nullable()();

  /// v109：主集之外本文件还覆盖的 AniDB 集，JSON `[[eid, 百分比], …]`（Shoko
  /// `CrossRef_File_Episode` 的 Percentage）；单集文件为 `''`。
  TextColumn get otherEpisodes => text().withDefault(const Constant(''))();

  /// v109：AniDB FILE `deprecated` 位——该文件已被标为过时版本。
  BoolColumn get isDeprecated => boolean().withDefault(const Constant(false))();

  /// v109：AniDB FILE `state` 位图（CRC 正误 / 文件版本 / 有无审查 / 章节）。
  IntColumn get fileState => integer().withDefault(const Constant(0))();

  /// v111：AniDB 动画类型原文（FILE amask 的 anime type：`TV Series` / `Movie` /
  /// `OVA` / `Web` / `TV Special` / `Music Video` / `Other`）；'' = 旧行未取到。
  /// Shoko 的作品形态（剧集 / 电影）由它决定，本仓单文件作品的 kind 跟它走。
  TextColumn get animeType => text().withDefault(const Constant(''))();
  IntColumn get resolvedAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => {ed2k, fileSize};

  @override
  List<String> get customConstraints => const <String>[
    'CHECK (length(ed2k) = 32)',
    'CHECK (file_size > 0)',
    'CHECK ((anidb_file_id IS NULL) = (anidb_anime_id IS NULL) '
        'AND (anidb_file_id IS NULL) = (anidb_episode_id IS NULL))',
  ];
}

/// Per-series sparse reader settings. Reset is retained as an LWW tombstone.
/// The uid is device-local; sync and backup resolve the bookKey before writing.
@DataClassName('MangaReaderOverrideRow')
class MangaReaderOverrides extends Table {
  TextColumn get bookUid => text()();
  TextColumn get overridesJson => text().withDefault(const Constant('{}'))();
  IntColumn get updatedAt => integer()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {bookUid};
}

// ── video_subtitle_glossaries（v119：视频字幕 AI 校对的作品级专名表）──────
/// 视频字幕 AI 校对（docs/specs/2026-10-19-video-asr-llm-subtitle-pipeline.md
/// 第 3 节 S0）的专名表：一部作品一行，各集共用。[glossaryJson] 是
/// `SubtitleGlossary.encode()` 的产物（条目 + 来源指纹 + 生成 / 编辑时刻），
/// 另把 [sourceFingerprint] / [userEditedAt] 上提成列，便于不解 JSON 判断「资料变了
/// 要不要重新生成」「用户动过没有」。
///
/// [workKey] 是 `SubtitleWorkContext.workKey`：`collection:<合集 id>` /
/// `work:<video_metadata_works.id>` / `folder:<sha1(目录)>` / `title:<sha1(标题)>`。
/// 前两种是本机自增 id，不跨设备：表随备份走（用户手编的条目是用户数据），但不进
/// live-sync / 合并导入。逻辑外键：合集 / 作品删掉后行不级联删除（重新刮削会换新
/// 作品 id，留着的旧行只是无人引用；用户的手编内容不因一次删库重刮就丢）。
@DataClassName('VideoSubtitleGlossaryRow')
class VideoSubtitleGlossaries extends Table {
  TextColumn get workKey => text()();
  TextColumn get glossaryJson => text()();

  /// 生成时所用资料的指纹（与 JSON 里的 `sourceFingerprint` 同值）；'' = 纯手填。
  TextColumn get sourceFingerprint => text().withDefault(const Constant(''))();

  /// 用户最近一次编辑的时刻（毫秒）；NULL = 没编辑过。
  IntColumn get userEditedAt => integer().nullable()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{workKey};
}

// ── video_subtitle_text_overrides（v143：用户手改的单条字幕文本 / 终点）────
/// 视频播放页字幕列表里用户改过的单条字幕：文本（反馈 gleDreKAvo / dpAsMkUjKT）与终点
/// （反馈 N1s4veFrjT）。
/// 字幕文件 / 内封轨 / 在线轨本身不动：这是一层**覆盖**，按「视频 + 字幕源」存，
/// 加载出 cue 后按 `(start_ms, original_text)` 命中就换成 [editedText]，用于显示、
/// 查词与制卡；删掉这一行 = 还原原文。
///
/// - [videoKey]：`bookUid`（播放列表 / 远端 host 播放列表第 2 集起是
///   `bookUid#<集下标>`，与远端字幕偏好键同一口径）。
/// - [sourceKey]：字幕源指针的归一化（`subtitleTextOverrideSourceKey`）：外挂文件取
///   `file:<文件名>`（不存绝对路径——数据根迁移不改它；ASR 每次产物文件名带时间戳，
///   重新生成的字幕自然是另一个源、旧改动不会误套到新识别结果上），内封 / 在线轨 /
///   YouTube 轨原样存指针，没有显式源的默认字幕存空串。
/// - [originalText]：解析出的原文，命中键的一部分；源字幕变了（重新识别 / 换版本）
///   对不上就不生效，不会把改动套到别的句子上。
/// - [editedText]：改后文本；只改了终点、没改字的行存原文（= [originalText]）。
/// - [editedEndMs]（v187 段 11，拍板台 N1s4veFrjT）：用户把这一句的终点改到的时刻
///   （字幕时间轴毫秒）；NULL = 终点没改，用字幕源里的。
/// - [editedStartMs]（v190）：字幕工作台打轴时把起点改到的时刻；NULL = 起点没改。
///   命中键仍是源里的 [startMs]，改起点不换键。
///
/// 设备本地数据：随备份「视频」类别出境，不进 live-sync。逻辑外键：删视频不级联
/// （同 video_subtitle_glossaries：用户手编内容不因一次删库重导就丢）。
@DataClassName('VideoSubtitleTextOverrideRow')
class VideoSubtitleTextOverrides extends Table {
  TextColumn get videoKey => text()();
  TextColumn get sourceKey => text()();
  IntColumn get startMs => integer()();
  TextColumn get originalText => text()();
  TextColumn get editedText => text()();
  IntColumn get editedEndMs => integer().nullable()();
  IntColumn get editedStartMs => integer().nullable()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{
    videoKey,
    sourceKey,
    startMs,
    originalText,
  };
}

// ── media_privacy_flags（v122：作品级「私密」标记）──────────────────────
/// 用户手动把一部作品标成私密：不上传排行榜、不推 Bangumi 进度（也不拿它的标题去
/// Bangumi 搜自动映射）、不发 Discord 动态。外部分级（扩展 contentWarning / 刮削 contentRating / 游戏
/// nsfw）只能模糊封面，本地书 / 本地漫画根本没有分级信号，所以要一个用户自己说了算
/// 的开关。
///
/// 键与 [TagAssignments] 同一套逻辑外键（[mediaKind] = `TagHostKind.dbValue`，
/// [entryKey]：epub=bookKey / srt=uid / video=bookUid / collection=合集 id 字符串 /
/// game=Galgames.id / music_album=albumUid），跨端身份换算也复用互联标签同步（标签清单条目上的可选
/// `privacy` 字段）：只有一台设备是排行榜上传设备，在别的设备上标的私密必须到得了它。
///
/// 一行两只时钟（LWW）：[privateAt] = 最近一次设为私密，[clearedAt] = 最近一次取消；
/// 私密 ⇔ privateAt 非空且（clearedAt 为空或 privateAt > clearedAt），相等取消胜
/// （与标签墓碑同口径）。取消不删行——删了就分不清「取消过」和「从没标过」，对端
/// 旧的私密戳会把它复活。宿主删除不级联：同 bookKey 重新导入仍是私密（宁可多藏）。
@DataClassName('MediaPrivacyFlagRow')
class MediaPrivacyFlags extends Table {
  TextColumn get mediaKind => text()();
  TextColumn get entryKey => text()();

  /// 最近一次设为私密的毫秒戳；NULL = 从没设过。
  IntColumn get privateAt => integer().nullable()();

  /// 最近一次取消私密的毫秒戳；NULL = 从没取消过。
  IntColumn get clearedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => <Column>{mediaKind, entryKey};
}

// ── media_nsfw_flags（v156：作品级「NSFW」标记）────────────────────────
/// 用户手动把一部作品标成 NSFW（拍板台 w04vrhUAaX：所有媒体都能标是否 NSFW）：
/// 「模糊 NSFW 封面」开着时库页 / 继续卡等封面消费端把它的封面打模糊，「制卡图片
/// 也模糊」开着时从它制的卡用模糊后的封面 / 页图。
///
/// 与 [MediaPrivacyFlags] 同形、同一套逻辑外键（[mediaKind] = `TagHostKind.dbValue`，
/// [entryKey]：epub=bookKey / srt=uid / video=bookUid / collection=合集 id 字符串），
/// 跨端也搭互联标签同步清单（条目上的可选 `nsfw` 字段）。两件事刻意分表：私密管
/// 出站（排行榜 / Bangumi），NSFW 管显示，两者互不蕴含。游戏不落这张表——游戏早有
/// 自己的成人向标记（`GalgameCustomData.nsfw` / 刮削 `metadata.nsfw`）。
///
/// 一行两只时钟（LWW）：[nsfwAt] = 最近一次标 NSFW，[clearedAt] = 最近一次取消；
/// NSFW ⇔ nsfwAt 非空且（clearedAt 为空或 nsfwAt > clearedAt），相等取消胜。取消
/// 不删行（理由同 [MediaPrivacyFlags]）。宿主删除不级联。
@DataClassName('MediaNsfwFlagRow')
class MediaNsfwFlags extends Table {
  TextColumn get mediaKind => text()();
  TextColumn get entryKey => text()();

  /// 最近一次标 NSFW 的毫秒戳；NULL = 从没标过。
  IntColumn get nsfwAt => integer().nullable()();

  /// 最近一次取消 NSFW 的毫秒戳；NULL = 从没取消过。
  IntColumn get clearedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => <Column>{mediaKind, entryKey};
}

// ── media_locked_flags（v171：作品级「上锁」标记）──────────────────────
/// 用户把一部作品「上锁」（拍板台 qiqSbvdxrk）：作品隐私分级的最高一级——
/// 公开 < 私密（[MediaPrivacyFlags]，管出站）< 上锁（本表）。上锁蕴含私密（不上传
/// 排行榜、不推 Bangumi，见 fushi_engine `media_privacy.dart`），并且在本次会话
/// 解锁之前，库页 / 首页卡片 / 搜索 / 合集等所有列表消费端都不显示它（app 端
/// `media_visibility.dart` 是唯一的过滤入口）。解锁只在内存里、每次启动都回到隐藏。
///
/// 与 [MediaPrivacyFlags] / [MediaNsfwFlags] 同形、同一套逻辑外键（[mediaKind] =
/// `TagHostKind.dbValue`，[entryKey]：epub=bookKey / srt=uid / video=bookUid /
/// collection=合集 id 字符串 / game=Galgames.id / musicAlbum=albumUid），跨端搭
/// 互联标签同步清单（条目上的可选 `locked` 字段）：一台设备上锁的作品，别的设备
/// 上同样藏起来。
///
/// 一行两只时钟（LWW）：[lockedAt] = 最近一次上锁，[clearedAt] = 最近一次解除；
/// 上锁 ⇔ lockedAt 非空且（clearedAt 为空或 lockedAt > clearedAt），相等解除胜。
/// 解除不删行（理由同 [MediaPrivacyFlags]）。宿主删除不级联：同键重新导入仍上锁
/// （宁可多藏）。
@DataClassName('MediaLockedFlagRow')
class MediaLockedFlags extends Table {
  TextColumn get mediaKind => text()();
  TextColumn get entryKey => text()();

  /// 最近一次上锁的毫秒戳；NULL = 从没上过锁。
  IntColumn get lockedAt => integer().nullable()();

  /// 最近一次解除上锁的毫秒戳；NULL = 从没解除过。
  IntColumn get clearedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => <Column>{mediaKind, entryKey};
}

// ── media_lock_credentials（v171：上锁作品的解锁口令摘要）────────────────
/// 上锁作品的解锁口令（拍板台 qiqSbvdxrk）：只存 PBKDF2-HMAC-SHA256 的盐 + 摘要
/// （[verifier] 是 `{"v","iter","salt","hash"}` JSON），不存口令本身。
///
/// **跟着上锁标记一起同步、一起进备份**：上锁标记会同步到别的设备，口令若只留在
/// 本机，一台既没设口令、系统验证也不可用的设备上，任何人「新设一个口令」就能打开
/// 同步来的锁。口令摘要随锁走，各设备认的是同一个口令。
///
/// 只有一行（[credentialKey] = `passcode`）。LWW：[updatedAt] 大的胜，相等时按
/// [verifier] 文本取大（NULL 视为空串）保证各端收敛。删除口令不删行，写
/// `verifier = NULL`（删除也要能同步出去）。
@DataClassName('MediaLockCredentialRow')
class MediaLockCredentials extends Table {
  TextColumn get credentialKey => text()();

  /// 口令摘要 JSON；NULL = 口令已删除。
  TextColumn get verifier => text().nullable()();

  /// 最近一次设置 / 修改 / 删除的毫秒戳。
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{credentialKey};
}

// ── library_organize_runs / library_organize_changes（AI 整理记录，schema v124）──
// spec `docs/specs/2026-10-20-ai-library-organize-design.md` §5.3：本机这一次整理
// 做了什么，供「整理记录」页与撤销用。**设备本地**：不同步、不进备份——别的设备有
// 自己的记录，撤销的结果经合集墓碑 / 拒绝键跨端传播。
@DataClassName('LibraryOrganizeRunRow')
class LibraryOrganizeRuns extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// `CollectionShelfDomain.name`：books / manga / video / games。
  TextColumn get domain => text()();

  /// `manual` | `auto`。
  TextColumn get trigger => text()();

  IntColumn get startedAt => integer()();
  IntColumn get finishedAt => integer().nullable()();

  /// `running` | `done` | `failed` | `cancelled` | `skipped`。
  TextColumn get status => text()();

  TextColumn get providerName => text().withDefault(const Constant(''))();
  TextColumn get model => text().withDefault(const Constant(''))();
  IntColumn get requestCount => integer().withDefault(const Constant(0))();
  IntColumn get inputTokens => integer().withDefault(const Constant(0))();
  IntColumn get outputTokens => integer().withDefault(const Constant(0))();

  /// 失败 / 跳过的脱敏原因码（`AiChatFailure.message` 或本地原因）；成功为 NULL。
  TextColumn get error => text().nullable()();
}

@DataClassName('LibraryOrganizeChangeRow')
class LibraryOrganizeChanges extends Table {
  IntColumn get id => integer().autoIncrement()();

  IntColumn get runId => integer().references(
    LibraryOrganizeRuns,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// `create` | `add` | `merge` | `evict` | `tag`。
  TextColumn get kind => text()();

  /// 改动落在哪个合集（自然键；改名 / 合并后按记录时的名字找）。
  TextColumn get collectionName => text()();
  TextColumn get collectionType => text()();
  TextColumn get organizeKey => text().nullable()();

  /// `rule` | `ai`：这一处是规则定的还是 AI 定的。
  TextColumn get source => text()();

  /// `high` | `medium`（规则恒 high）。
  TextColumn get confidence => text()();

  /// 撤销所需的全部细节（JSON）：成员清单、被合并合集的快照、标签名等。
  TextColumn get payloadJson => text()();

  /// 撤销时刻；NULL = 未撤销。
  IntColumn get undoneAt => integer().nullable()();
}

// ── ai_agent_sessions / ai_agent_actions（AI 助手，schema v136）──────────────
// spec `docs/specs/2026-10-26-ai-operations-agent-design.md` §5.3 / D3 / D5：AI 助手的
// 对话存档与它做过的操作记录，供「操作记录」页与撤销用。与 library_organize_* 同一口径：
// **设备本地**——不同步、不进备份；本机按期限清理（D5 对话存档 30 天），清理只删记录
// 与快照，不动已生效的改动。v141 起会话按 Profile 归属（[AiAgentSessions.profileUid]，
// 会话列表只列当前 Profile 的）；操作记录仍不分 Profile。

/// AI 助手的一场对话（整场序列化成 [payloadJson]）。一行 = 一场会话，消息（条目 +
/// 模型历史）属于这场会话、随它整体存取；会话列表只投影元数据列，不读 [payloadJson]。
@DataClassName('AiAgentSessionRow')
@TableIndex(
  name: 'idx_ai_agent_sessions_origin_updated',
  columns: {#originPeerId, #updatedAt},
)
@TableIndex(
  name: 'idx_ai_agent_sessions_profile_updated',
  columns: {#profileUid, #updatedAt},
)
@TableIndex(name: 'idx_ai_agent_sessions_updated', columns: {#updatedAt})
class AiAgentSessions extends Table {
  /// 会话 id（调用方生成）。
  TextColumn get id => text()();

  /// 会话标题。首次落库时取首条用户消息摘要（`aiAgentSessionAutoTitle`），之后整场
  /// 重存**不再改写**；只有用户重命名（`renameAiAgentSession`）会改它。
  TextColumn get title => text()();

  /// `general` | `reader` | `manga` | `video` | `system`。
  TextColumn get scene => text()();

  /// 整场会话 JSON（调用方序列化，已剔除凭据）。
  TextColumn get payloadJson => text()();

  IntColumn get totalTokens => integer().withDefault(const Constant(0))();

  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  /// v141：会话所属 Profile 的全局身份（`profiles.uid`），首次落库时按当前激活
  /// Profile 盖戳，之后不改。用 uid 而不是本机自增 `profiles.id`：本表设备本地、覆盖
  /// 恢复后原样回灌，而 `profiles` 随备份恢复，自增 id 会对不上。空串 = 归属不明
  /// （v141 前的存档且迁移时解析不出激活 Profile 的 uid），对所有 Profile 可见。
  TextColumn get profileUid => text().withDefault(const Constant(''))();

  /// v144：互联 host 替已配对设备跑的远端会话是**哪台设备**发起的
  /// （`fushi_paired_peers.peer_id`，配对时对端上报的稳定设备 id，重新配对不变）。
  /// 首次落库时盖戳，之后不改——本机续接这场会话也不改，发起的设备照样能在自己的
  /// 会话列表里看到它。空串 = 本机发起（或用共享口令开的、认不出设备的老会话）。
  /// 已配对设备经 `/api/assistant/history` 只能列 / 续接 / 改名 / 删除自己发起的。
  TextColumn get originPeerId => text().withDefault(const Constant(''))();

  @override
  Set<Column> get primaryKey => <Column>{id};
}

/// AI 助手执行过的一次操作（§5.3）。
@DataClassName('AiAgentActionRow')
@TableIndex(name: 'idx_ai_agent_actions_created', columns: {#createdAt})
@TableIndex(
  name: 'idx_ai_agent_actions_session',
  columns: {#sessionId, #createdAt},
)
class AiAgentActions extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// `ai_agent_sessions.id`。**没有外键**：会话存档按期限删掉后，操作记录仍可保留到
  /// 自己的期限；设备本地表在覆盖恢复后原样回灌，外键也会打断回灌。
  TextColumn get sessionId => text()();

  /// 操作目录 id（如 `settings.set`）。
  TextColumn get opId => text()();

  /// 参数 JSON（调用方已剔除凭据）。
  TextColumn get argsJson => text()();

  /// `read` | `write` | `irreversible`。
  TextColumn get risk => text()();

  /// `auto`（可逆、直接执行）| `user`（用户点了确认）。
  TextColumn get confirmation => text()();

  /// `ok` 或错误短码。
  TextColumn get resultCode => text()();

  /// 撤销载荷 JSON；NULL = 不可撤销。
  TextColumn get undoPayloadJson => text().nullable()();

  /// 给人看的改前 / 改后。
  TextColumn get beforeText => text().nullable()();
  TextColumn get afterText => text().nullable()();

  IntColumn get createdAt => integer()();

  /// 撤销时刻；NULL = 未撤销。
  IntColumn get undoneAt => integer().nullable()();

  /// `done` | `superseded` | `failed`；NULL = 未撤销。
  TextColumn get undoStatus => text().nullable()();
}

// ── web_browser_*（内置浏览器，schema v128）────────────────────────────
// 历史 / 书签（含文件夹）随备份走、经聚合快照跨端同步（删除写 sync_deletion_tombstones，
// 种类 `webhistory` / `webbookmark`）；标签页会话、最近关闭、下载记录是**设备本地**：
// 不同步、不进备份。无痕标签页的任何数据都不进这几张表。

/// 浏览历史：同一 url 一行（访问合并：标题取最近一次、次数累加）。
///
/// 跨端身份就是 [url] 本身；合并按 url 并集，次数取大、最近访问取大、标题跟最近访问走。
@DataClassName('WebBrowserHistoryRow')
class WebBrowserHistory extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get url => text().unique()();
  TextColumn get title => text().withDefault(const Constant(''))();

  /// 最近一次访问的毫秒戳。
  IntColumn get lastVisitedAt => integer()();
  IntColumn get visitCount => integer().withDefault(const Constant(1))();
}

/// 浏览器书签与书签文件夹（[url] 为 NULL = 文件夹）。
///
/// [parentId] 是本机自增 id 的逻辑外键（NULL = 根目录），删文件夹由 store 显式级联并
/// 逐条写墓碑。跨端身份是 [uid]（随机生成、永不改变）；wire 上父级用父文件夹的 uid 表示，
/// 落地时按 uid 换回本机 id。合并按 uid 取 [updatedAt] 大者（LWW）。
@DataClassName('WebBrowserBookmarkRow')
class WebBrowserBookmarks extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get uid => text().unique()();
  TextColumn get title => text()();
  TextColumn get url => text().nullable()();
  IntColumn get parentId => integer().nullable()();
  IntColumn get position => integer().withDefault(const Constant(0))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
}

/// 标签页会话（设备本地）：整份覆盖，[position] 即标签顺序。
@DataClassName('WebBrowserSessionTabRow')
class WebBrowserSessionTabs extends Table {
  IntColumn get position => integer()();

  /// 标签页 id（壳生成的字符串，只在本机有意义）。
  TextColumn get tabId => text()();
  TextColumn get url => text()();
  TextColumn get title => text().withDefault(const Constant(''))();

  /// 是否为当前激活的标签页（至多一行为真）。
  BoolColumn get active => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => <Column>{position};
}

/// 最近关闭的标签页（设备本地，最多保留 25 条）。
@DataClassName('WebBrowserClosedTabRow')
class WebBrowserClosedTabs extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get url => text()();
  TextColumn get title => text().withDefault(const Constant(''))();
  IntColumn get closedAt => integer()();

  /// 关闭时在标签列表里的位置（恢复时尽量放回原位）。
  IntColumn get tabIndex => integer().withDefault(const Constant(0))();
}

/// 浏览器下载记录（设备本地）。
@DataClassName('WebBrowserDownloadRow')
class WebBrowserDownloads extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get url => text()();
  TextColumn get fileName => text()();
  TextColumn get mimeType => text().nullable()();
  IntColumn get totalBytes => integer().nullable()();
  IntColumn get receivedBytes => integer().withDefault(const Constant(0))();

  /// `running` | `completed` | `failed` | `cancelled`。
  TextColumn get state => text()();

  /// 下载落盘的本机绝对路径；完成前为 NULL。
  TextColumn get savedPath =>
      text().nullable().map(const StoredPathConverter())();
  IntColumn get startedAt => integer()();
}

// ── media_links（跨模块作品图谱，schema v129）───────────────────────────
/// 跨模块作品图谱的一条连接（spec `docs/specs/2026-10-24-cross-media-links.md`）：
/// `(from_kind, from_key) —relation→ (to_kind, to_key)`。不另起「作品」实体取代
/// 各模块数据，只加一层连接。
///
/// 端点种类 / 关系的值域见 `MediaLinkKind` / `MediaLinkRelation`（落库值冻结）；
/// 键是各模块的**本地**稳定身份（书 bookKey、视频 bookUid、合集 id 字符串、游戏
/// `Galgames.id`、音乐 uid），跨端换算只在互联同步清单里做（`media_link_sync.dart`），
/// 与标签映射同一套。端点不设外键：目标条目本机不存在时照常保留（详情页显示「未入库」
/// 灰卡），宿主删除也不级联。
///
/// 一行三态（`MediaLinkState`）：[deletedAt] 非空 = 已删除 / 已否决（墓碑，推断
/// 不得重复提议同一对条目）；否则 [isUserConfirmed] 决定是「同一作品」事实还是
/// 「可能相关」建议。跨端合并整行 LWW（按 [updatedAt]），所以删除 / 否决只写墓碑
/// 不删行——删了就分不清「否决过」和「从没提过」，对端的旧行会把它复活。
@DataClassName('MediaLinkRow')
class MediaLinks extends Table {
  TextColumn get fromKind => text()();
  TextColumn get fromKey => text()();

  /// `MediaLinkRelation.dbValue`。无方向关系（same_work）落库前两端已按
  /// `canonicalMediaLinkEndpoints` 排序。
  TextColumn get relation => text()();
  TextColumn get toKind => text()();
  TextColumn get toKey => text()();

  /// 关系内的角色：theme_song 的 `op` / `ed` / `insert` / `theme`，cast 的角色名等。
  TextColumn get role => text().nullable()();

  /// 适用集数范围（theme_song 用，如 `1-12`）；NULL = 全部。
  TextColumn get episodeRange => text().nullable()();

  /// `MediaLinkSource`：`manual` 或推断来源名（vndb / mal / ai …）。
  TextColumn get source => text().withDefault(const Constant('manual'))();

  /// 推断置信度 0..1；手动连接为 NULL。
  RealColumn get confidence => real().nullable()();

  /// `confirmed_by == 'user'` 的镜像（存量持久化名冻结：备份合并、旧版同步对端还在
  /// 读写它）。由 DB 写入口与 [confirmedBy] 一起维护，调用方不单独写。
  BoolColumn get isUserConfirmed =>
      boolean().withDefault(const Constant(false))();

  /// v159：谁让这条连接生效（`MediaLinkConfirmer`）：`user` = 用户手动连接 / 确认；
  /// `ai` = AI 按门槛直接生效（可撤销，用户确认后升为 `user`）；NULL = 建议。
  /// 非空即「已生效」，`user` 压过 `ai`。见 AI 库管家设计稿 §5.3。
  TextColumn get confirmedBy => text().nullable()();

  /// 推断理由（AI 的「为什么认为是同一作品」、确定性判据的证据摘要）。
  TextColumn get reason => text().nullable()();

  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  /// 删除 / 否决时刻（墓碑）；NULL = 存活。
  IntColumn get deletedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => <Column>{
    fromKind,
    fromKey,
    relation,
    toKind,
    toKey,
  };
}

// ── progress_only_books / progress_only_positions ─────────────────────
/// v187（段 9）：互联 host 上「只存进度」的书进度记录（设计稿
/// `docs/specs/2026-11-28-progress-only-books-design.md`）。
///
/// 同一本本地书（典型：`.mokuro` 漫画卷）留在多台 client 上、host 不存文件时，host 替
/// client 们记住这本书的书级进度。只有新 client 对**合格**的本地书显式要求
/// （`createProgressOnly`）才建行；书真进了 host 书库，host 经书级进度仓按「严格较新者胜」
/// 并进它的书级进度并删掉本行（收养，fushi_engine `LocalProgressOnlyHost`）。host 读写这个
/// 书键的进度前在同一事务里先收养，对端看到的永远是并过之后的值。
///
/// 为什么不直接写 `reader_positions`：那张表被备份、书架、sweep 快照、删书级联、统计整表
/// 读，合成的 bookUid 会漏进所有这些地方，而且正是 host 写入闸门要挡的「孤儿行」。
///
/// 设备本地（backup device-local 清单）：client 会重建，带到别的设备反而会给那台设备
/// 可能用别的键存的书种下进度。
@DataClassName('ProgressOnlyBookRow')
class ProgressOnlyBooks extends Table {
  /// wire 书键（client 的 `epub_books.bookKey`）。
  TextColumn get bookKey => text()();

  /// 与 `reader_positions.sectionIndex` 同义。
  IntColumn get sectionIndex => integer()();

  /// 与 `reader_positions.normCharOffset` 同义。
  IntColumn get normCharOffset => integer()();

  /// 与 `reader_positions.charOffset` 同义；-1 = 无精确偏移。
  IntColumn get charOffset => integer().withDefault(const Constant(-1))();

  /// host 的 LWW / CAS 时间戳，口径同 `reader_positions.updatedAt`。
  IntColumn get updatedAt => integer()();

  /// 首次写入时刻：管理页列表与诊断用，不上 wire。
  IntColumn get createdAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{bookKey};
}

/// v187（段 9）：互联 host 上「只存进度」的播放位置记录（有声书 / 视频，设计稿同
/// [ProgressOnlyBooks]）。
///
/// 两种条目的位置形状与规则完全相同（毫秒位置 + 时间戳，同一个
/// 寄存器语义 `PlaybackPositionRegister`），所以共一张表、按 [kind] 分：`audiobook` 的
/// [itemKey] 是有声书 wire 身份（`audiobook_identities.progress_key`），`video` 的 [itemKey]
/// 是 `video_books.bookUid`（只记整条 / 第 0 集）。条目真进了 host 库，host 经该种位置的唯一
/// 写者（`AudiobookStateStore` / `VideoProgressStore`）按「严格较新者胜」并进去并删掉本行。
/// 设备本地，理由同 [ProgressOnlyBooks]。
@DataClassName('ProgressOnlyPositionRow')
class ProgressOnlyPositions extends Table {
  /// 条目种类（`ProgressOnlyPositionKind.wireValue`：`audiobook` / `video`）。
  TextColumn get kind => text()();

  /// 条目 wire 身份（见类注释）。
  TextColumn get itemKey => text()();

  /// 播放位置（毫秒）。
  IntColumn get positionMs => integer()();

  /// host 的 LWW / CAS 时间戳（epoch 毫秒），口径同真条目位置的时间戳。
  IntColumn get updatedAt => integer()();

  /// 首次写入时刻：管理页列表与诊断用，不上 wire。
  IntColumn get createdAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{kind, itemKey};
}

// ── progress_only_manga_series / progress_only_manga_chapters ─────────
/// v187（段 10）：互联 host 上「只存进度」的在线源章节式漫画作品记录（设计稿
/// `docs/specs/2026-11-28-progress-only-books-design.md` §7，外部 PR #4666）。
///
/// 同一部在线源（Mihon / 网页漫画）作品留在几台 client 的书架上、host 书库里没有时，host 替
/// client 们记住每章阅读状态。每章一行在 [ProgressOnlyMangaChapters]；本表是作品那一份：显示名、
/// 建立时刻，也是记录上限按「条」计数的单位（一部作品算一条，与 [ProgressOnlyBooks] /
/// [ProgressOnlyPositions] 共用同一个上限）。
///
/// 作品行与章行同生同灭：只在新 client 显式要求（`createProgressOnly`）且至少写下一章时同一事务
/// 一起建；管理页删除与收养时一起删。host 书库收下同键的作品（任一入库路径），fushi_engine
/// `LocalProgressOnlyHost` 经章状态仓（`MangaProgressStore`，章状态的唯一写者）按章「较新者胜」
/// 并进它的 `manga_chapter_states` 并删掉两表的这个键（收养）。设备本地，理由同 [ProgressOnlyBooks]。
@DataClassName('ProgressOnlyMangaSeriesRow')
class ProgressOnlyMangaSeries extends Table {
  /// wire 书键（client 在线漫画书架行的 `epub_books.bookKey`：运行时前缀 + 身份三元组摘要）。
  TextColumn get bookKey => text()();

  /// client 上报的作品名：只给管理页显示（书键是摘要，人看不懂），不参与任何判定。
  TextColumn get title => text().withDefault(const Constant(''))();

  /// 首次写入时刻：管理页列表与诊断用，不上 wire。
  IntColumn get createdAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{bookKey};
}

/// v187（段 10）：[ProgressOnlyMangaSeries] 那部作品的每章阅读状态。
///
/// 列与 `manga_chapter_states` 一一对应（同一个按章寄存器次序 `MangaChapterRegister`），只是书
/// 身份换成 wire 书键：host 书库里没有这部作品，也就没有 uid。章行从不单删（同
/// `manga_chapter_states`），只随作品记录整体删除或收养。
@DataClassName('ProgressOnlyMangaChapterRow')
class ProgressOnlyMangaChapters extends Table {
  /// wire 书键，= [ProgressOnlyMangaSeries.bookKey]。
  TextColumn get bookKey => text()();

  /// 源内章节身份，与 `manga_chapter_states.chapterKey` 同义。
  TextColumn get chapterKey => text()();

  /// 与 `manga_chapter_states.lastPage` 同义。
  IntColumn get lastPage => integer().withDefault(const Constant(0))();

  /// 与 `manga_chapter_states.lastFraction` 同义。
  IntColumn get lastFraction => integer().withDefault(const Constant(-1))();

  /// 与 `manga_chapter_states.pageCount` 同义。
  IntColumn get pageCount => integer().nullable()();

  /// 与 `manga_chapter_states.readAt` 同义。
  IntColumn get readAt => integer().nullable()();

  /// 与 `manga_chapter_states.updatedAt` 同义：按章 LWW 的依据。
  IntColumn get updatedAt => integer()();

  /// 与 `manga_chapter_states.viewedAt` 同义：落地时与已有的取大，不参与 LWW。
  IntColumn get viewedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => <Column>{bookKey, chapterKey};
}
