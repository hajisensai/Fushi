/// BUG-1174：数据根迁移「哪些持久化字段承载绝对路径、迁移要不要改写」的**单一真相源**。
///
/// 历史上这份知识只活在 [DataRootMigrator] 的一串 UPDATE 语句里，于是每加一列存路径的
/// 字段就漏一次：TODO-1255 漏了 video_books.cover_path（迁移后视频封面全占位），
/// BUG-1174 又一次性发现漏了 galgames.cover_path、video_books.subtitle_source ×2、
/// media_items.image_url、整张 profile_settings 和 5 个 pref key。注释拦不住这种遗漏
/// ——注释不会红。把清单**声明化**并由源码扫描守卫
/// （test/storage/path_rebase_coverage_guard_test.dart）比对：新增路径列而忘了登记就在
/// CI 上红，而不是等用户数据坏了才发现。
///
/// 与 sync/pref_redaction_policy.dart 同款骨架：一份声明 + 一个谓词 + 多处消费。
library;

import 'package:flutter/foundation.dart';

import 'package:fushi_engine/media/media_pref_keys.dart'
    show dbSourcePrefKey, kReaderSourcePersistedKey;

import 'package:fushi/src/utils/adaptive/page_backdrop_style.dart'
    show
        kPageBackdropLandscapeImagePrefKey,
        kPageBackdropModuleImagesPrefKey,
        kPageBackdropPortraitImagePrefKey,
        kPageBackdropSeedCachePrefKey;

/// 一个持久化字段在数据根迁移里的处置。
enum PathRebaseKind {
  /// 落在 **documents（内容/书库）根**下的绝对路径 —— 迁移必须 rebase 到新 documents 根。
  documentsRooted,

  /// 落在 **support（数据库）根**下的绝对路径 —— 迁移必须重挂到新 support 根
  /// （按文件名，见 LocalAudioManager.resolveInternalPath）。
  supportRooted,

  /// 用户自选的**外部**绝对路径（外部素材目录 / 游戏安装位置 / 系统工具 / 文件选择器
  /// 上次目录）—— 不在数据根内，迁移**绝不能**动它，动了就让外部资源失联。
  externalUserPath,

  /// 不是文件系统绝对路径：相对 href、裸文件名、成员引用、远端 URL、枚举/编码值、
  /// 与路径无关的结构化 JSON。
  notAPath,

  /// 第 3 批 D2 的逻辑路径（`StoredPath` 文本形态：`fushi-root://<根>/<rel>`、
  /// `fushi-src://<来源>/<rel>`、`fushi-ext:<外部绝对路径>`），或根下相对路径（与
  /// `StoredPath` 的 rel 同口径，根由同行的根 id 列给出）。运行期按根注册表解析，换数据
  /// 位置不需要改写——迁移**绝不能**把它当绝对路径动。
  storedPath,
}

/// 一列 Drift 列的迁移处置声明。
///
/// [table] / [column] 用 packages/fushi_core/lib/src/database/tables.dart（及第 3 批的 batch3_tables.dart）里的
/// **Dart 名**（表类名 + 列 getter 名），因为守卫测试扫的就是那份源码；SQL 名由 drift
/// 从它派生（全仓无 named() 显式改名），两者一一对应。
@immutable
class PathRebaseColumn {
  const PathRebaseColumn(this.table, this.column, this.kind, this.reason);

  /// 表定义文件里的 Dart 表类名（如 VideoBooks）。
  final String table;

  /// 表定义文件里的 Dart 列 getter 名（如 coverPath）。
  final String column;

  final PathRebaseKind kind;

  /// 为什么是这个处置。**必填**：豁免一列必须给得出理由，否则下一个人无从判断该不该
  /// 改判。守卫测试断言非空。
  final String reason;

  /// 迁移是否必须改写这一列。
  bool get mustRebase =>
      kind == PathRebaseKind.documentsRooted ||
      kind == PathRebaseKind.supportRooted;

  /// drift 默认的 snake_case SQL 列名。守卫据此断言 must-rebase 列真的出现在迁移器里。
  String get sqlColumn => column.replaceAllMapped(
    RegExp('[A-Z]'),
    (Match m) => '_${m[0]!.toLowerCase()}',
  );

  @override
  String toString() => '$table.$column($kind)';
}

/// pref 值承载路径的形态（决定用哪个改写器）。
enum PathValueShape {
  /// 裸绝对路径（空串 = 未设置）。
  bare,

  /// JSON 字符串数组，每个元素是绝对路径。
  jsonStringList,

  /// JSON map，value 是 subtitleSource 四态编码（本地已下载 = 绝对路径）。
  subtitleSourceMapJson,

  /// JSON map，value 是绝对路径的字符串数组（`{key: [path, ...]}`）。
  stringListMapJson,

  /// 字体 catalog：{version, fonts:[{id,name,path}]}。
  fontCatalogJson,

  /// 字体列表：[{name,path,enabled}]。
  fontListJson,

  /// 本地发音库列表（PrefCodec s: tag + JSON 对象数组，按**文件名**重挂）。
  localAudioDbsJson,

  /// typed 音频来源配置（PrefCodec j: tag + JSON 对象数组，仅 localAudio 条目带 path）。
  audioSourceConfigsJson,

  /// v55 legacy 游戏库 JSON 数组，仅 coverPath 字段是数据根内路径。
  legacyGalgameLibraryJson,

  /// 不承载数据根内路径。
  none,
}

/// 一个 Drift preferences / profile_settings KV 键的迁移处置声明。
@immutable
class PathRebasePref {
  const PathRebasePref(this.key, this.kind, this.shape, this.reason);

  /// pref key 的**字面值**。经编码器生成的键（dbSourcePrefKey(kReaderSourcePersistedKey, ...)）
  /// 也写展开后的字面值，守卫按字面值比对。
  final String key;

  final PathRebaseKind kind;
  final PathValueShape shape;
  final String reason;

  bool get mustRebase =>
      kind == PathRebaseKind.documentsRooted ||
      kind == PathRebaseKind.supportRooted;

  @override
  String toString() => '$key($kind/$shape)';
}

/// 各表定义文件（tables.dart、batch3_tables.dart）里承载路径（或名字形似路径、要逐列写明
/// 处置）的 TextColumn 的处置声明：名字带 path|dir|root|url|source|file|json 的列全在这里，
/// 外加名字看不出、但确实承载路径 / KV 的列（preferences.value、profile_settings.value、
/// galgames.launchArgs、galgames.upscalingMode、video_playback_settings.secondarySubtitle）。
/// 其余 TextColumn 登记在 [kPathFreeTextColumns]。
///
/// 守卫双向比对：TextColumn 两处都没登记红、声明了但列已不存在也红。
/// 按表定义文件出现顺序排列，便于人工对照。
const List<PathRebaseColumn> kPathRebaseColumns = <PathRebaseColumn>[
  // ── media_open_history（v80 最近打开流，取代 media_items）──────────
  // v124 AI 整理记录：改动细节 JSON（合集名 / 成员键 / 分组键）与「规则 / AI」来源
  // 标记。BUG-5461 起被删合集的身份快照（撤销按原 id 还原用）带合集行原值，其中
  // 有自有封面 / 附加图的绝对路径：那是撤销用的历史快照，不是供重开的路径引用，
  // 迁移不改写；还原时文件不在了的路径直接清掉（dropMissingCollectionAssetRefs）。
  PathRebaseColumn(
    'LibraryOrganizeChanges',
    'payloadJson',
    PathRebaseKind.notAPath,
    '成员键与合集快照 JSON；身份快照里的封面路径是撤销用历史值，还原时文件不在即清掉。',
  ),
  PathRebaseColumn(
    'LibraryOrganizeChanges',
    'source',
    PathRebaseKind.notAPath,
    '`rule` / `ai` 来源标记，不是来源路径。',
  ),
  // v136 AI 助手对话存档与操作记录（设备本地历史记录）：JSON 是当时的对话 / 参数 /
  // 撤销载荷快照，不是供重开的路径引用，数据根迁移不改写。
  PathRebaseColumn(
    'AiAgentSessions',
    'payloadJson',
    PathRebaseKind.notAPath,
    '整场对话 JSON 快照，历史记录，无路径引用。',
  ),
  PathRebaseColumn(
    'AiAgentSessions',
    'profileUid',
    PathRebaseKind.notAPath,
    'v141 会话所属 Profile 的全局身份（profiles.uid），不是路径。',
  ),
  PathRebaseColumn(
    'AiAgentActions',
    'argsJson',
    PathRebaseKind.notAPath,
    '操作参数 JSON 快照（记录当时调用了什么），不是路径引用。',
  ),
  PathRebaseColumn(
    'AiAgentActions',
    'undoPayloadJson',
    PathRebaseKind.notAPath,
    '撤销载荷 JSON（操作前的值快照），不是路径引用。',
  ),
  PathRebaseColumn(
    'MediaLinks',
    'source',
    PathRebaseKind.notAPath,
    '作品图谱连接来源（manual / mal / ai …），不是来源路径。',
  ),
  PathRebaseColumn(
    'MediaOpenHistory',
    'mediaSource',
    PathRebaseKind.notAPath,
    '媒体源标识（MediaSource.uniqueKey），不是路径。',
  ),
  PathRebaseColumn(
    'MediaOpenHistory',
    'snapshotJson',
    PathRebaseKind.documentsRooted,
    '展示/重开载荷 JSON；其中 imageUrl 键可能是本地书封面的 '
        'file://<绝对路径> URI（候选全在 <documents>/fushi_books 下），由 '
        '_rebaseMediaOpenHistory 逐行解码改写；其余键（audioUrl/extraUrl 等）为远端 '
        'URL 或无路径数据，scheme 非 file 时改写器原样跳过。',
  ),

  // ── anki_mappings ─────────────────────────────────────────────────
  PathRebaseColumn(
    'AnkiMappings',
    'exportFieldKeysJson',
    PathRebaseKind.notAPath,
    '字段 key 列表 JSON，无路径。',
  ),
  PathRebaseColumn(
    'AnkiMappings',
    'creatorFieldKeysJson',
    PathRebaseKind.notAPath,
    '字段 key 列表 JSON，无路径。',
  ),
  PathRebaseColumn(
    'AnkiMappings',
    'creatorCollapsedFieldKeysJson',
    PathRebaseKind.notAPath,
    '字段 key 列表 JSON，无路径。',
  ),
  PathRebaseColumn(
    'AnkiMappings',
    'tagsJson',
    PathRebaseKind.notAPath,
    '标签字符串列表 JSON，无路径。',
  ),
  PathRebaseColumn(
    'AnkiMappings',
    'enhancementsJson',
    PathRebaseKind.notAPath,
    '增强功能 key 映射 JSON，无路径。',
  ),
  PathRebaseColumn(
    'AnkiMappings',
    'actionsJson',
    PathRebaseKind.notAPath,
    '快捷操作 key 列表 JSON，无路径。',
  ),

  // ── preferences / profile_settings（KV 承载列）──────────────────────
  PathRebaseColumn(
    'Preferences',
    'value',
    PathRebaseKind.documentsRooted,
    'KV 承载列：逐 key 的处置见 [kPathRebasePrefs]。documents / support 两族都有。',
  ),
  PathRebaseColumn(
    'ProfileSettings',
    'value',
    PathRebaseKind.documentsRooted,
    'BUG-1174 最阴的一处：ProfileRepository.snapshotCurrentSettings 把**每一条**非'
        '排除 Drift pref 原样复制进来（category=pref），applyProfile 再原样写回 '
        'preferences。迁移只改 preferences 的话，用户切一次 Profile 就把刚 rebase 好的'
        '路径整体回滚回旧值——迁移当天一切正常、几天后突然坏，极难归因。'
        '必须与 preferences 用**同一个**改写函数、覆盖**所有** Profile 的快照。',
  ),

  // ── audiobooks ────────────────────────────────────────────────────
  PathRebaseColumn(
    'Audiobooks',
    'audioRoot',
    PathRebaseKind.documentsRooted,
    '复制导入模式 = <documents>/audiobooks/<hash>；folder 模式的外部目录（遗留、当前'
        '无写入点）不以旧根开头 → 天然跳过。',
  ),
  PathRebaseColumn(
    'Audiobooks',
    'audioPathsJson',
    PathRebaseKind.documentsRooted,
    'JSON 字符串数组；复制模式是持久目录内绝对路径，「引用原文件」模式是外部路径（天然跳过）。',
  ),
  PathRebaseColumn(
    'Audiobooks',
    'alignmentPath',
    PathRebaseKind.documentsRooted,
    '<documents>/audiobooks/<hash>/ 下的字幕副本绝对路径。',
  ),

  // ── audio_cues ────────────────────────────────────────────────────
  PathRebaseColumn(
    'AudioCues',
    'tokenTimingJson',
    PathRebaseKind.notAPath,
    'v160 逐 token 发射时间 JSON（token 文本 + 相对毫秒偏移），无路径。',
  ),

  // ── srt_books ─────────────────────────────────────────────────────
  PathRebaseColumn(
    'SrtBooks',
    'audioRoot',
    PathRebaseKind.documentsRooted,
    '同 Audiobooks.audioRoot。',
  ),
  PathRebaseColumn(
    'SrtBooks',
    'audioPathsJson',
    PathRebaseKind.documentsRooted,
    '同 Audiobooks.audioPathsJson。',
  ),
  PathRebaseColumn(
    'SrtBooks',
    'srtPath',
    PathRebaseKind.documentsRooted,
    '持久目录内 SRT 副本绝对路径。',
  ),
  PathRebaseColumn(
    'SrtBooks',
    'coverPath',
    PathRebaseKind.documentsRooted,
    '<documents>/audiobooks/<hash>/cover.<ext> 绝对路径。',
  ),
  PathRebaseColumn(
    'SrtBooks',
    'audioMissingDismissedPathsJson',
    PathRebaseKind.storedPath,
    'v183（I1，吸收 srt_book_audio_missing_dismissed_ 键族）：关掉「音频缺失」提示时那组'
        '音频路径的 JSON 数组，元素是 StoredPath 文本形态（I1 迁移段写入时已转成逻辑路径），'
        '换根不改写。',
  ),
  PathRebaseColumn(
    'SrtBooks',
    'detachedAudioPathsJson',
    PathRebaseKind.storedPath,
    'v183（I1，吸收 srt_book_detached_audio_paths_ 键族）：已解绑音频路径的 JSON 数组，'
        '元素是 StoredPath 文本形态，换根不改写。',
  ),

  // ── dictionary_metadata / dictionary_history ──────────────────────
  PathRebaseColumn(
    'DictionaryMetadata',
    'metadataJson',
    PathRebaseKind.notAPath,
    '词典元数据 JSON（标题/版本/作者），无路径。',
  ),
  PathRebaseColumn(
    'DictionaryMetadata',
    'hiddenLanguagesJson',
    PathRebaseKind.notAPath,
    '语言代码列表 JSON，无路径。',
  ),
  PathRebaseColumn(
    'DictionaryMetadata',
    'collapsedLanguagesJson',
    PathRebaseKind.notAPath,
    '语言代码列表 JSON，无路径。',
  ),
  PathRebaseColumn(
    'DictionaryMetadata',
    'expandedLanguagesJson',
    PathRebaseKind.notAPath,
    '语言代码列表 JSON，无路径。',
  ),
  PathRebaseColumn(
    'RemoteDictionaryMetadata',
    'sourceLanguage',
    PathRebaseKind.notAPath,
    '服务器托管词典的词头语言（BCP-47 标签），无路径。',
  ),
  PathRebaseColumn(
    'DictionaryHistory',
    'resultJson',
    PathRebaseKind.notAPath,
    '查询结果快照 JSON（词条文本），无路径。',
  ),

  // ── media_tracking_mappings / media_tracking_suggestions（媒体追踪）────
  PathRebaseColumn(
    'MediaTrackingMappings',
    'linkSource',
    PathRebaseKind.notAPath,
    'v145 关联来源标记 manual / id / auto / suggestion（TrackingLinkSource），'
        '不是来源路径。',
  ),
  PathRebaseColumn(
    'MediaTrackingSuggestions',
    'detailsJson',
    PathRebaseKind.notAPath,
    '远端条目事实 JSON（titles / authors / totalChapters / finalVolume / '
        'finished，见 toDetailsJson），无路径。',
  ),

  // ── epub_books ────────────────────────────────────────────────────
  PathRebaseColumn(
    'EpubBooks',
    'coverPath',
    PathRebaseKind.notAPath,
    '**相对 href**（相对 extractDir）/ PDF 的 cover.png / 漫画的相对路径。迁移器仍把'
        '它送进改写器，是防御性 no-op（不以旧根开头 → 原样返回）。',
  ),
  PathRebaseColumn(
    'EpubBooks',
    'epubPath',
    PathRebaseKind.notAPath,
    '多语义：普通导入 = 裸 basename / PDF = document.pdf / 漫画 = manga.json / '
        '来源库扫描 = **外部**绝对路径。四种都不是数据根内路径，改写恒 no-op；调用'
        '保留作防御。',
  ),
  PathRebaseColumn(
    'EpubBooks',
    'extractDir',
    PathRebaseKind.documentsRooted,
    '<documents>/fushi_books/<bookKey> 绝对目录。',
  ),
  PathRebaseColumn(
    'EpubBooks',
    'chaptersJson',
    PathRebaseKind.notAPath,
    '书内相对 href 列表，无绝对路径。',
  ),
  PathRebaseColumn(
    'EpubBooks',
    'tocJson',
    PathRebaseKind.notAPath,
    '书内相对 href 目录树，无绝对路径。',
  ),
  PathRebaseColumn(
    'EpubBooks',
    'sourceMetadata',
    PathRebaseKind.notAPath,
    '来源库扫描元数据 JSON，无本机数据根路径。',
  ),

  // ── video_books ───────────────────────────────────────────────────
  PathRebaseColumn(
    'VideoBooks',
    'videoPath',
    PathRebaseKind.documentsRooted,
    '三态：数据根内下载副本（<documents>/remote_videos、videos）/ 用户原位外部视频 / '
        'http(s) 流 URL。后两态不以旧根开头 → 天然跳过。',
  ),
  PathRebaseColumn(
    'VideoBooks',
    'subtitleSource',
    PathRebaseKind.documentsRooted,
    'BUG-1174 漏项。四态编码（video_subtitle_source.dart:362-430）：外挂 = 裸绝对'
        '路径（多为 <documents>/video_subtitles/<basename> 内部副本）/ 内嵌 = '
        'embedded:<n> / 关闭 = off: / 无偏好 = null。**只有绝对路径态**参与改写，'
        '另两个哨兵显式判掉（不靠「不以旧根开头」这个巧合）。video_subtitles 在搬移'
        '白名单里 → 不改写 = 所有外挂字幕失联，查词与双字幕一并失效。',
  ),
  PathRebaseColumn(
    'VideoBooks',
    'coverPath',
    PathRebaseKind.documentsRooted,
    '<documents>/video_covers/<sanitize(bookUid)>.jpg（TODO-1255 补的漏项）。',
  ),
  PathRebaseColumn(
    'VideoBooks',
    'playlistJson',
    PathRebaseKind.documentsRooted,
    'JSON 对象数组 [{title,path}]，path 与 videoPath 同语义。',
  ),
  PathRebaseColumn(
    'VideoBooks',
    'streamSpecJson',
    PathRebaseKind.notAPath,
    'TODO-1157 流媒体加载凭据 {subtitleUrl,subtitleFileName,referer,userAgent}，'
        '全是远端 URL / HTTP header，无本机路径。',
  ),

  // ── video_file_specs（v95 规格探测缓存）────────────────────────────
  PathRebaseColumn(
    'VideoFileSpecs',
    'filePath',
    PathRebaseKind.documentsRooted,
    '本表的**主键**，与 video_books.video_path 同语义（数据根内下载副本 / 用户原位'
        '外部文件）。不改写 = 数据根搬家后整张规格缓存的键全部指向旧路径，永远命不中，'
        '每个条目都要重探一遍（几百个文件的 ffprobe）。虽是可重建的缓存，但改写成本'
        '只是一条 UPDATE，没有理由让用户白等。',
  ),
  PathRebaseColumn(
    'VideoFileSpecs',
    'audioTracksJson',
    PathRebaseKind.notAPath,
    'ffprobe 音轨事实数组 [{index,codec,channels,language,title,标志位}]，'
        '全是流属性与语言 tag，无任何文件系统路径。',
  ),
  PathRebaseColumn(
    'VideoFileSpecs',
    'subtitleTracksJson',
    PathRebaseKind.notAPath,
    '内封字幕轨事实数组，与 audioTracksJson 同型——内封轨没有外部文件，'
        '外挂字幕路径存在 video_books.subtitle_source，不在本表。',
  ),

  // ── anidb_file_identities（v106 AniDB 文件级身份）──────────────────
  PathRebaseColumn(
    'AnidbFileIdentities',
    'filePath',
    PathRebaseKind.documentsRooted,
    '与 video_books.video_path 同语义的「最近一次看到这份内容的路径」，不是主键'
        '（主键是 ed2k + file_size），只用于「路径 + 大小 + mtime 命中就免重算哈希」。'
        '不改写 = 数据根搬家后每个文件都要重算一遍 ED2K（几十 GB 的顺序读）才能'
        '按内容键命中；改写只是一条 UPDATE。',
  ),
  PathRebaseColumn(
    'AnidbFileIdentities',
    'ed2k',
    PathRebaseKind.notAPath,
    'ED2K 哈希十六进制，内容键。',
  ),

  // ── 统计 / 收藏 ────────────────────────────────────────────────────
  PathRebaseColumn(
    'FavoriteSentences',
    'source',
    PathRebaseKind.notAPath,
    '收藏来源枚举值（book/video/audiobook/lyrics/game/manga/music/web），不是路径。',
  ),
  PathRebaseColumn(
    'FavoriteSentences',
    'originSourceId',
    PathRebaseKind.notAPath,
    '远端来源身份（v179，`jellyfin:<地址>|<用户>` / `plex:<机器>|<账号>`），'
        '与 MediaServerConfig.sourceId 同口径，不是本机路径。',
  ),
  PathRebaseColumn(
    'FavoriteWords',
    'sourceType',
    PathRebaseKind.notAPath,
    '统计桶枚举值（book/video/...），不是路径。',
  ),
  PathRebaseColumn(
    'MiningStatistics',
    'sourceType',
    PathRebaseKind.notAPath,
    '统计桶枚举值，不是路径。',
  ),
  PathRebaseColumn(
    'LookupMiningCounters',
    'sourceType',
    PathRebaseKind.notAPath,
    '统计桶枚举值，不是路径。',
  ),
  PathRebaseColumn(
    'MinedSentences',
    'source',
    PathRebaseKind.notAPath,
    '跳转/统计来源标识（book | video | audiobook | lyrics），不是路径。',
  ),
  PathRebaseColumn(
    'StatisticsTombstones',
    'sourceType',
    PathRebaseKind.notAPath,
    '统计桶枚举值，不是路径。',
  ),

  // ── media_sources（来源库扫描根）────────────────────────────────────
  PathRebaseColumn(
    'MediaCollections',
    'sourceFolderPath',
    PathRebaseKind.externalUserPath,
    '目录自动合集的用户外部目录身份，与 media_sources.rootPath 同源，不随数据根搬迁。',
  ),
  PathRebaseColumn(
    'MediaSources',
    'rootPath',
    PathRebaseKind.externalUserPath,
    '用户自选的**外部**扫描目录 / 带 scheme 的远端根，不在数据根内。改写它会让整个'
        '外部库失联（迁移器 :727-728 已显式声明跳过）。',
  ),
  PathRebaseColumn(
    'MediaSources',
    'configJson',
    PathRebaseKind.notAPath,
    '远端来源连接参数 JSON（host/port/user/tls），无本机路径。',
  ),
  PathRebaseColumn(
    'MusicAutoSourceDismissals',
    'rootPath',
    PathRebaseKind.externalUserPath,
    '用户删掉的自动音乐来源根（v145），与 MediaSources.rootPath 同语义：视频来源根下的'
        '外部目录，不随数据根改写。',
  ),

  // ── 合集 / 系列封面来源 ─────────────────────────────────────────────
  PathRebaseColumn(
    'Series',
    'coverSource',
    PathRebaseKind.notAPath,
    '成员引用 <mediaType>|<entryKey>，不是路径。',
  ),
  PathRebaseColumn(
    'MediaCollections',
    'coverSource',
    PathRebaseKind.notAPath,
    '成员引用 <mediaType>|<entryKey>，不是路径。',
  ),
  PathRebaseColumn(
    'MediaCollections',
    'coverPath',
    PathRebaseKind.documentsRooted,
    'BUG-1211 合集自有封面：<documents>/video_covers/collections/<id>.jpg'
        '（VideoStorage.collectionCoversDir；现有下载导入与历史刮削记录均可能写入）。与 '
        'video_books.cover_path / galgames.cover_path 完全同型 → 不改写 = '
        '换过封面的合集在换数据根后全部退回成员借用链，用户看到封面「自己变了」。',
  ),

  // ── book_custom_css ───────────────────────────────────────────────
  PathRebaseColumn(
    'BookCustomCss',
    'relativePath',
    PathRebaseKind.notAPath,
    '相对 extractDir 的相对路径，不是绝对路径。',
  ),

  // ── video_scrape_meta（刮削快照）───────────────────────────────────
  PathRebaseColumn(
    'VideoScrapeMeta',
    'source',
    PathRebaseKind.notAPath,
    'ScrapeSource 枚举名（当前 anidb/tmdb；亦可为历史来源名），不是路径。',
  ),
  PathRebaseColumn(
    'VideoScrapeMeta',
    'tagsJson',
    PathRebaseKind.notAPath,
    '标签 JSON 数组，无路径。',
  ),
  PathRebaseColumn(
    'VideoScrapeMeta',
    'infoboxJson',
    PathRebaseKind.notAPath,
    'infobox JSON 数组，无路径。',
  ),
  PathRebaseColumn(
    'VideoScrapeMeta',
    'detailUrl',
    PathRebaseKind.notAPath,
    '远端条目详情页 URL，不是本机路径。',
  ),

  // ── collection_scrape_meta（合集级刮削资料，schema v64 / BUG-1310）────
  PathRebaseColumn(
    'CollectionScrapeMeta',
    'source',
    PathRebaseKind.notAPath,
    'ScrapeSource 枚举名（当前 anidb/tmdb；亦可为历史来源名），不是路径。',
  ),
  PathRebaseColumn(
    'CollectionScrapeMeta',
    'tagsJson',
    PathRebaseKind.notAPath,
    '标签 JSON 数组，无路径。',
  ),
  PathRebaseColumn(
    'CollectionScrapeMeta',
    'infoboxJson',
    PathRebaseKind.notAPath,
    'infobox JSON 数组，无路径。',
  ),
  PathRebaseColumn(
    'CollectionScrapeMeta',
    'detailUrl',
    PathRebaseKind.notAPath,
    '远端条目详情页 URL，不是本机路径。',
  ),
  PathRebaseColumn(
    'CollectionScrapeMeta',
    'backdropPath',
    PathRebaseKind.documentsRooted,
    'BUG-1310 合集横版背景：<documents>/video_covers/collections/'
        '<id>_backdrop.jpg（与同表兄弟 media_collections.cover_path 同目录、'
        '现仅作为历史本地刮削资产继续读取）。'
        '与 media_collections.cover_path 完全同型 → 不改写 = 换数据根后详情页'
        'hero 背景变死链，静默退回海报模糊垫底，用户看到背景「自己没了」。',
  ),

  // ── media_images（媒体附加图组，schema v68 / Jellyfin 图组对齐）──────
  PathRebaseColumn(
    'MediaImages',
    'bookUid',
    PathRebaseKind.notAPath,
    '归属视频的 bookUid 逻辑外键，不是路径。',
  ),
  PathRebaseColumn(
    'MediaImages',
    'kind',
    PathRebaseKind.notAPath,
    'MediaImageKind 枚举值（backdrop/logo/title_card），不是路径。',
  ),
  PathRebaseColumn(
    'MediaImages',
    'path',
    PathRebaseKind.documentsRooted,
    'v68 附加图组落盘位：<documents>/video_covers/collections/（合集归属）与 '
        '<documents>/video_covers/images/（视频归属）两个目录族，与合集封面'
        '完全同型 → 不改写 = 换数据根后 hero 背景/logo、续播横卡全部死链，'
        '静默退回海报模糊垫底。',
  ),
  PathRebaseColumn(
    'MediaImages',
    'sourceUrl',
    PathRebaseKind.notAPath,
    '来源远程 URL（重下/诊断用），不是本机路径。',
  ),
  // ── item_scrape_meta / item_images（单本书 / 字幕书 / 游戏刮削资料，v155）──
  PathRebaseColumn(
    'ItemScrapeMeta',
    'source',
    PathRebaseKind.notAPath,
    '刮削源名（bangumi / dlsite / vndb / manual …），不是路径。',
  ),
  PathRebaseColumn(
    'ItemScrapeMeta',
    'tagsJson',
    PathRebaseKind.notAPath,
    '标签 JSON 数组，无路径。',
  ),
  PathRebaseColumn(
    'ItemScrapeMeta',
    'detailUrl',
    PathRebaseKind.notAPath,
    '远端条目详情页 URL，不是本机路径。',
  ),
  PathRebaseColumn(
    'ItemImages',
    'path',
    PathRebaseKind.documentsRooted,
    'v161 条目附加图落盘位：<documents>/video_covers/items/（与 media_images '
        '同目录族）→ 不改写 = 换数据根后书架 / 游戏库系列色块的横版背景全部死链，'
        '静默退回书封摆法（DataRootMigrator._rebaseItemImages）。',
  ),
  PathRebaseColumn(
    'ItemImages',
    'sourceUrl',
    PathRebaseKind.notAPath,
    '来源远程 URL（重下/诊断用），不是本机路径。',
  ),

  // ── collection_relations（合集相关作品边表，schema v66 / TODO-2484）──
  PathRebaseColumn(
    'CollectionRelations',
    'bookUid',
    PathRebaseKind.notAPath,
    'v162 单视频起点的 bookUid 外键，不是路径。',
  ),
  PathRebaseColumn(
    'CollectionRelations',
    'targetBookUid',
    PathRebaseKind.notAPath,
    'v162 已绑定单视频目标的 bookUid 外键，不是路径。',
  ),
  PathRebaseColumn(
    'CollectionRelations',
    'source',
    PathRebaseKind.notAPath,
    'ScrapeSource 枚举名（当前 anidb/tmdb；亦可为历史来源名），不是路径。',
  ),
  PathRebaseColumn(
    'CollectionRelations',
    'coverUrl',
    PathRebaseKind.notAPath,
    '关联条目封面的远端 URL，不是本机路径。',
  ),
  PathRebaseColumn(
    'CollectionRelations',
    'coverPath',
    PathRebaseKind.documentsRooted,
    '关联条目封面下载后的本地落盘位（<documents>/video_covers/ 目录族，与'
        '合集封面同型）。当前尚无写入方（下载归 UI 接力线程），但列语义即'
        '文档根内路径 —— 不改写 = 换数据根后相关作品卡封面变死链。',
  ),

  // ── video_metadata_* / video_sidecar_artifacts（schema v77）────────
  PathRebaseColumn(
    'VideoMetadataPeople',
    'profileUrl',
    PathRebaseKind.notAPath,
    '人物头像的远端 provider URL，不是本机路径。',
  ),
  PathRebaseColumn(
    'VideoMetadataPeople',
    'profilePath',
    PathRebaseKind.externalUserPath,
    '预留给媒体来源旁的人物头像 sidecar；位于用户选择的来源根，不随 Fushi 数据根迁移。',
  ),
  PathRebaseColumn(
    'VideoMetadataCharacters',
    'imageUrl',
    PathRebaseKind.notAPath,
    '角色图片的远端 provider URL，不是本机路径。',
  ),
  PathRebaseColumn(
    'VideoMetadataCharacters',
    'imagePath',
    PathRebaseKind.externalUserPath,
    '预留给媒体来源旁的角色图片 sidecar；位于用户选择的来源根，不随 Fushi 数据根迁移。',
  ),
  PathRebaseColumn(
    'VideoMetadataProviderIdentities',
    'externalUrl',
    PathRebaseKind.notAPath,
    'provider 条目详情页的远端 URL，不是本机路径。',
  ),
  PathRebaseColumn(
    'VideoMetadataRawSnapshots',
    'rawJson',
    PathRebaseKind.notAPath,
    'provider 原始响应的结构化 JSON，不承载本机数据根路径。',
  ),
  PathRebaseColumn(
    'VideoMetadataImages',
    'remoteUrl',
    PathRebaseKind.notAPath,
    '待下载或重下的 provider/Fanart 远端图片 URL。',
  ),
  PathRebaseColumn(
    'VideoMetadataImages',
    'localPath',
    PathRebaseKind.externalUserPath,
    'v77 来源刮削写在用户媒体目录旁的图片 sidecar 绝对路径；来源根是外部用户路径。',
  ),
  PathRebaseColumn(
    'VideoSourceScrapeRuns',
    'summaryJson',
    PathRebaseKind.notAPath,
    '来源刮削运行摘要与错误计数 JSON，无本机路径。',
  ),
  PathRebaseColumn(
    'VideoSidecarArtifacts',
    'path',
    PathRebaseKind.externalUserPath,
    'Fushi 生成的 NFO/图片在用户媒体来源目录中的规范绝对路径；不得随应用数据根改写。',
  ),

  // ── video_subtitle_glossaries（schema v119，视频字幕 AI 校对专名表）──
  PathRebaseColumn(
    'VideoSubtitleGlossaries',
    'glossaryJson',
    PathRebaseKind.notAPath,
    '专名表 JSON（正式写法 / 读音 / 误写 / 备注 + 指纹与时刻），不含本机路径。',
  ),
  PathRebaseColumn(
    'VideoSubtitleGlossaries',
    'sourceFingerprint',
    PathRebaseKind.notAPath,
    '生成专名表所用资料的摘要指纹（撞正则是因为 source），不是路径。',
  ),

  // ── video_subtitle_text_overrides（schema v143，用户手改的单条字幕文本）──
  PathRebaseColumn(
    'VideoSubtitleTextOverrides',
    'sourceKey',
    PathRebaseKind.notAPath,
    '字幕源归一化键：外挂文件只存 `file:<文件名>`（刻意不存绝对路径，数据根迁移'
        '不影响命中），其余是 embedded:<n> / 在线轨键，不是路径。',
  ),

  // ── video_metadata_extras（schema v69 本地/在线附加内容）──────────
  PathRebaseColumn(
    'VideoMetadataExtras',
    'sourceKind',
    PathRebaseKind.notAPath,
    '附加内容来源枚举（local/online），不是路径。',
  ),
  PathRebaseColumn(
    'VideoMetadataExtras',
    'remoteUrl',
    PathRebaseKind.notAPath,
    '在线预告或花絮的远端 URL，不是本机路径。',
  ),
  PathRebaseColumn(
    'VideoMetadataExtras',
    'thumbnailUrl',
    PathRebaseKind.notAPath,
    '在线附加内容缩略图的远端 URL，不是本机路径。',
  ),
  PathRebaseColumn(
    'VideoMetadataExtras',
    'thumbnailPath',
    PathRebaseKind.documentsRooted,
    '本地 NCOP/NCED 等附加视频复用 VideoBook.coverPath，位于 '
        '<documents>/video_covers；必须与原视频封面一起重挂。',
  ),

  // ── web_mine_queue（schema v90，网页播放器自动制卡队列，device-local）──
  PathRebaseColumn(
    'WebMineQueue',
    'fieldsJson',
    PathRebaseKind.notAPath,
    '弹窗点击时冻结的 Anki 字段映射 JSON（词头/释义/句子文本），不含本机路径。',
  ),

  // ── web_browser_*（schema v128，内置浏览器）──────────────────────────
  PathRebaseColumn(
    'WebBrowserHistory',
    'url',
    PathRebaseKind.notAPath,
    '浏览历史的网页 URL，不是本机路径。',
  ),
  PathRebaseColumn(
    'WebBrowserBookmarks',
    'url',
    PathRebaseKind.notAPath,
    '书签的网页 URL（NULL = 文件夹），不是本机路径。',
  ),
  PathRebaseColumn(
    'WebBrowserSessionTabs',
    'url',
    PathRebaseKind.notAPath,
    '标签页会话里的网页 URL，不是本机路径。',
  ),
  PathRebaseColumn(
    'WebBrowserClosedTabs',
    'url',
    PathRebaseKind.notAPath,
    '最近关闭标签页的网页 URL，不是本机路径。',
  ),
  PathRebaseColumn(
    'WebBrowserDownloads',
    'url',
    PathRebaseKind.notAPath,
    '下载来源的远端 URL，不是本机路径。',
  ),
  PathRebaseColumn(
    'WebBrowserDownloads',
    'fileName',
    PathRebaseKind.notAPath,
    '下载文件的裸文件名（展示用），不是绝对路径。',
  ),
  PathRebaseColumn(
    'WebBrowserDownloads',
    'savedPath',
    PathRebaseKind.externalUserPath,
    '浏览器下载落盘位置在系统下载目录 / 用户选的目录，不在数据根内；数据根迁移不搬'
        '下载文件，也绝不能改写这一列（改了反而指向不存在的文件）。',
  ),

  // ── pending_mine_queue（schema v116，设备端待发制卡队列，device-local）──
  PathRebaseColumn(
    'PendingMineQueue',
    'id',
    PathRebaseKind.notAPath,
    '128-bit 随机 hex 行身份；载荷文件 <support>/pending_mine_queue/<id>.json 的文件名'
        '由它派生，表内不存任何路径列——数据根迁移整目录搬 support 即可，无需改写。',
  ),

  // SRS（v117 起的 9 张表）2026-10-23 起不在 tables.dart 里：归 Rust 的 srs.db
  // （docs/specs/2026-10-23-srs-rust-store.md）。那些列全是身份 / 规范事件 JSON / 本机状态，
  // 笔记字段里的媒体引用只存文件名，数据根迁移随 support 目录整搬 srs.db 即可，无需改写。
  // ── remote_audio_bindings（schema v137，字幕书的远端音频绑定，device-local）──
  // 全是协议名 / 服务器配置 id / 条目 id / 音轨 JSON（ino、偏移、时长、文件名）；
  // 音频在服务器上，本机没有任何路径列，数据根迁移无需改写。
  PathRebaseColumn(
    'RemoteAudioBindings',
    'serverConfigId',
    PathRebaseKind.notAPath,
    '本机设置里的服务器配置 id，不是路径。',
  ),
  PathRebaseColumn(
    'RemoteAudioBindings',
    'itemId',
    PathRebaseKind.notAPath,
    '服务器上的条目 id，不是路径。',
  ),
  PathRebaseColumn(
    'RemoteAudioBindings',
    'tracksJson',
    PathRebaseKind.notAPath,
    '服务器音轨表（ino / 偏移 / 时长 / 文件名），文件名只是显示用，不是本机路径。',
  ),

  // ── video_download_*（schema v78，device-local 持久流水线）────────
  PathRebaseColumn(
    'VideoDownloadJobs',
    'resourceProvider',
    PathRebaseKind.notAPath,
    '资源 provider/实例身份，不是路径。',
  ),
  PathRebaseColumn(
    'VideoDownloadJobs',
    'selectedResourceId',
    PathRebaseKind.notAPath,
    'provider 侧资源 ID，不是路径。',
  ),
  PathRebaseColumn(
    'VideoDownloadJobs',
    'resourceTitle',
    PathRebaseKind.notAPath,
    '发布标题文本，不是路径。',
  ),
  PathRebaseColumn(
    'VideoDownloadJobs',
    'coverUrl',
    PathRebaseKind.notAPath,
    '发现来源的远端封面 URL，不是本机路径。',
  ),
  PathRebaseColumn(
    'VideoDownloadJobs',
    'identityJson',
    PathRebaseKind.notAPath,
    'v94 发现页身份快照 JSON（VideoMediaReference：providerId/mediaId/标题/原名/别名/年份/季集号 + tmdb/imdb/tvdb/anidb/anilist/bangumi 等外部 id），全是标识与文本，不承载任何路径。',
  ),
  PathRebaseColumn(
    'VideoDownloadJobs',
    'backendProfileId',
    PathRebaseKind.notAPath,
    '下载后端配置身份，不是文件路径。',
  ),
  PathRebaseColumn(
    'VideoDownloadJobs',
    'observedSavePath',
    PathRebaseKind.documentsRooted,
    '下载后端报告的保存根（后端坐标）。内置引擎用默认下载根 <documents>/anime_downloads/content '
        '时它就是数据根内的本机路径，随数据根搬走（resume 同步改写，BUG-3541），不改写就停在'
        '旧根（BUG-3542）。外接远端 qBittorrent 的远端坐标、用户自选的外部下载根都不在旧根下，'
        'DocumentsPathRebaser 按搬移作用域原样跳过；远端坐标仍由显式 remote→local 映射解释。',
  ),
  PathRebaseColumn(
    'VideoDownloadJobs',
    'targetRelativeRoot',
    PathRebaseKind.notAPath,
    '受管来源内的相对整理根，不是绝对路径。',
  ),
  PathRebaseColumn(
    'VideoDownloadJobFiles',
    'originalRelativePath',
    PathRebaseKind.notAPath,
    '下载后端内的原始相对路径。',
  ),
  PathRebaseColumn(
    'VideoDownloadJobFiles',
    'currentRelativePath',
    PathRebaseKind.notAPath,
    '下载后端内保持做种的当前相对路径。',
  ),
  PathRebaseColumn(
    'VideoDownloadJobFiles',
    'targetRelativePath',
    PathRebaseKind.notAPath,
    '受管来源内的目标相对路径。',
  ),
  PathRebaseColumn(
    'VideoDownloadJobFiles',
    'finalAbsolutePath',
    PathRebaseKind.documentsRooted,
    '下载保存根内的最终视频绝对路径（原位做种），是任务与 VideoBooks.videoPath 的唯一纽带。'
        '默认下载根 <documents>/anime_downloads/content 在搬移白名单里：文件与 videoPath '
        '一起被搬/改写，这列不改写就与库行失配；用户自选的外部下载根不在作用域内，'
        'DocumentsPathRebaser 按「位于被搬移顶层项下才改写」天然跳过。',
  ),
  PathRebaseColumn(
    'VideoDownloadJobSubtitles',
    'originalFileName',
    PathRebaseKind.notAPath,
    'provider 返回的原始字幕文件名，不是绝对路径。',
  ),
  PathRebaseColumn(
    'VideoDownloadJobSubtitles',
    'stagedPath',
    PathRebaseKind.documentsRooted,
    '新任务暂存文件与视频 sidecar 同目录：视频在默认下载根（<documents>/anime_downloads）'
        '下时随数据根一起搬走，必须同步改写；外部下载根 / legacy 外部原路径不在搬移作用域内，'
        '按作用域判据原样保留。',
  ),
  PathRebaseColumn(
    'VideoDownloadJobSubtitles',
    'finalPath',
    PathRebaseKind.documentsRooted,
    '与视频同目录的字幕 sidecar 绝对路径；与 finalAbsolutePath 同判据——位于被搬移的'
        '默认下载根下才改写，外部下载根原样保留。',
  ),
  PathRebaseColumn(
    'VideoDownloadSubscriptions',
    'resourceProvider',
    PathRebaseKind.notAPath,
    '资源 provider/实例身份，不是路径。',
  ),
  PathRebaseColumn(
    'VideoDownloadSubscriptions',
    'coverUrl',
    PathRebaseKind.notAPath,
    '发现来源的远端封面 URL，不是本机路径。',
  ),
  PathRebaseColumn(
    'VideoDownloadSubscriptions',
    'filterJson',
    PathRebaseKind.notAPath,
    '严格版本规则 JSON（组、分辨率、编码、语言），不承载路径或凭据。',
  ),
  PathRebaseColumn(
    'VideoDownloadSubscriptions',
    'identityJson',
    PathRebaseKind.notAPath,
    'v94 发现页身份快照 JSON（VideoMediaReference：providerId/mediaId/标题/原名/别名/年份/季集号 + tmdb/imdb/tvdb/anidb/anilist/bangumi 等外部 id），全是标识与文本，不承载任何路径。',
  ),
  PathRebaseColumn(
    'VideoDownloadSubscriptions',
    'backendProfileId',
    PathRebaseKind.notAPath,
    '下载后端配置身份，不是文件路径。',
  ),
  PathRebaseColumn(
    'VideoDownloadSubscriptionItems',
    'resourceProvider',
    PathRebaseKind.notAPath,
    '资源 provider/实例身份，不是路径。',
  ),
  PathRebaseColumn(
    'VideoDownloadSubscriptionItems',
    'selectedResourceId',
    PathRebaseKind.notAPath,
    'provider 侧资源 ID，不是路径。',
  ),

  // ── galgames ──────────────────────────────────────────────────────
  PathRebaseColumn(
    'Galgames',
    'exePath',
    PathRebaseKind.externalUserPath,
    '用户外部游戏安装位置（hook 注入目标），不在数据根内。',
  ),
  PathRebaseColumn(
    'Galgames',
    'workdir',
    PathRebaseKind.externalUserPath,
    '游戏工作目录（默认取 exe 所在目录），外部路径。',
  ),
  PathRebaseColumn(
    'Galgames',
    'launchArgs',
    PathRebaseKind.externalUserPath,
    '用户原样输入的命令行整行，可能内嵌外部绝对路径（如 --save="D:\\My Saves"）。'
        '**绝不能** rebase：它不是单一路径，切分/改写都会毁掉用户的启动参数。',
  ),
  PathRebaseColumn(
    'Galgames',
    'upscalingMode',
    PathRebaseKind.notAPath,
    '窗口超分档位枚举 key（auto/installed_only/off，空串 = 未设置），不是路径。',
  ),
  PathRebaseColumn(
    'Galgames',
    'coverPath',
    PathRebaseKind.documentsRooted,
    'BUG-1174 漏项：<documents>/game_covers/<id>.<ext>（AppPaths.gameCoversDirectory，'
        '落盘唯一入口 galgame_cover_resolver.dart:300-320）。与 TODO-1255 的 '
        'video_books.cover_path 完全同型 → 不改写 = 整个游戏库封面退化成默认手柄图标。',
  ),
  PathRebaseColumn(
    'Galgames',
    'primarySource',
    PathRebaseKind.notAPath,
    '主展示源枚举（bgm/vndb/mixed/custom），不是路径。',
  ),
  PathRebaseColumn(
    'Galgames',
    'customDataJson',
    PathRebaseKind.notAPath,
    '用户覆盖层 JSON；其中 coverSource 是**刮削源枚举 key**（bgm/vndb）而非本机文件路径。',
  ),
  PathRebaseColumn(
    'GalgameSources',
    'source',
    PathRebaseKind.notAPath,
    '元数据源 key（bgm/vndb），不是路径。',
  ),
  PathRebaseColumn(
    'GalgameSources',
    'dataJson',
    PathRebaseKind.notAPath,
    '刮削快照 JSON（远端字段，含远端封面 URL），无本机路径。',
  ),

  // ── Mihon 漫画扩展（PR#594）────────────────────────────────────────
  // 这一组全部 notAPath，但理由分两类，别混：
  //  ① 远端 URL / 标识符 / 结构化 JSON —— 本来就不是本机路径；
  //  ② apkPath —— 是路径，但存的是**相对 mihon 根**的相对路径
  //     （`MihonManager` 写库时是 `p.join('extensions', '<pkg>.apk')`，读时由
  //     `resolveApkPath` 现场 join `rootDirectory`）。数据根一动，`rootDirectory`
  //     跟着 `databaseDirectory` 自然变，相对段无需改写——这正是相对存储的意义。
  //     谁要是把它改回绝对路径，就必须同时改成 supportRooted 并在
  //     DataRootMigrator 里补改写，否则换数据根后全部已装扩展当场失效。
  PathRebaseColumn(
    'MangaExtensionStores',
    'indexUrl',
    PathRebaseKind.notAPath,
    '扩展仓库的远端 https 索引地址（同时是主键），不是本机路径。',
  ),
  PathRebaseColumn(
    'MangaExtensionStores',
    'extensionListUrl',
    PathRebaseKind.notAPath,
    '仓库可选的远端扩展清单地址，不是本机路径。',
  ),
  PathRebaseColumn(
    'MangaExtensionStores',
    'contactJson',
    PathRebaseKind.notAPath,
    '仓库维护者联系方式 JSON（远端字段），无本机路径。',
  ),
  PathRebaseColumn(
    'MangaExtensions',
    'storeUrl',
    PathRebaseKind.notAPath,
    '该扩展来自哪个远端仓库索引地址，不是本机路径。',
  ),
  PathRebaseColumn(
    'MangaExtensions',
    'apkPath',
    PathRebaseKind.notAPath,
    '**相对** mihon 根的相对路径（`extensions/<pkg>.apk`），读时由 '
        'MihonManager.resolveApkPath 现场 join rootDirectory；数据根移动后相对段'
        '不变，无需 rebase。改成绝对路径就必须改判 supportRooted。',
  ),
  PathRebaseColumn(
    'MangaOnlineSources',
    'sourceId',
    PathRebaseKind.notAPath,
    '扩展内的来源数字 ID（字符串化），不是路径。',
  ),
  PathRebaseColumn(
    'MangaOnlineSources',
    'baseUrl',
    PathRebaseKind.notAPath,
    '来源站点的远端 https 地址，不是本机路径。',
  ),
  PathRebaseColumn(
    'MangaSourcePreferences',
    'sourceId',
    PathRebaseKind.notAPath,
    '同上，来源数字 ID，不是路径。',
  ),
  PathRebaseColumn(
    'MangaSourcePreferences',
    'valueJson',
    PathRebaseKind.notAPath,
    '扩展自定义偏好值的 JSON 编码（扩展私有语义），无本机路径。',
  ),

  // ── update_feed_entries（v101 统一更新提醒）────────────────────────
  PathRebaseColumn(
    'UpdateFeedEntries',
    'detailJson',
    PathRebaseKind.notAPath,
    '提醒条目的跳转身份 JSON：合集 id、书 uid、源内 chapterKey、release 页的远端 '
        'https 地址。**刻意不存本地文件路径**——真要打开的文件由目标域自己按当前'
        '数据根解析（合集/书走既有打开链路），这里只存身份，故数据根搬家与本列无关。',
  ),

  // ── manga_download_jobs（v103 漫画下载队列）──────────────────────
  // 本表**没有路径列**：章目录由消费方按 (bookKey, chapterKey) 在当前数据根下
  // 解析，任务行只存身份 / 状态 / 进度。逐列登记 notAPath 是为了把「无路径」
  // 这个判断写成显式声明，而不是靠守卫正则恰好没命中。
  PathRebaseColumn(
    'MangaDownloadJobs',
    'jobId',
    PathRebaseKind.notAPath,
    '由 kind/bookKey/chapterKey 派生的 sha256 前缀，不是路径。',
  ),
  PathRebaseColumn(
    'MangaDownloadJobs',
    'kind',
    PathRebaseKind.notAPath,
    '枚举值 chapter / mokuro_volume。',
  ),
  PathRebaseColumn(
    'MangaDownloadJobs',
    'bookKey',
    PathRebaseKind.notAPath,
    '在线条目 bookKey 或 mokuro:<seriesName>，是身份不是目录。',
  ),
  PathRebaseColumn(
    'MangaDownloadJobs',
    'chapterKey',
    PathRebaseKind.notAPath,
    '源内章 key / mokuro 卷名，是身份不是目录。',
  ),
  PathRebaseColumn(
    'MangaDownloadJobs',
    'runtime',
    PathRebaseKind.notAPath,
    '枚举值 mihon / aidoku / interconnect / mokuro_moe。',
  ),
  PathRebaseColumn(
    'MangaDownloadJobs',
    'title',
    PathRebaseKind.notAPath,
    '展示用作品名快照。',
  ),
  PathRebaseColumn(
    'MangaDownloadJobs',
    'chapterTitle',
    PathRebaseKind.notAPath,
    '展示用章名快照。',
  ),
  PathRebaseColumn(
    'MangaDownloadJobs',
    'status',
    PathRebaseKind.notAPath,
    '枚举值 queued / running / done / failed / cancelled。',
  ),
  PathRebaseColumn(
    'MangaDownloadJobs',
    'lastError',
    PathRebaseKind.notAPath,
    '最近一次失败的错误文案（可能夹带异常里的路径片段，但那是诊断文本，'
        '不会被任何代码当路径解析）。',
  ),

  // ── manga_reader_overrides（v112 漫画阅读器每作品覆盖）──────────────
  PathRebaseColumn(
    'MangaReaderOverrides',
    'overridesJson',
    PathRebaseKind.notAPath,
    '稀疏阅读器设置 JSON（枚举值与数值），无路径。',
  ),

  // ── 第 3 批（v183，fushi_core batch3_tables.dart）────────────────────
  PathRebaseColumn(
    'SchemaMigrationSegments',
    'detailJson',
    PathRebaseKind.notAPath,
    '段账本的诊断计数 JSON（只写不读）；宿主文件步骤记下的搬迁源 / 目标只供人工回滚'
        '对照，不被任何代码当路径解析。',
  ),
  PathRebaseColumn(
    'ManagedFiles',
    'rootId',
    PathRebaseKind.notAPath,
    'StorageRootId.name 枚举值。',
  ),
  PathRebaseColumn(
    'ManagedFiles',
    'relPath',
    PathRebaseKind.storedPath,
    '受管根下相对路径（与 StoredPath 的 rel 同口径，根由 rootId 给出）。',
  ),
  PathRebaseColumn(
    'ManagedFileRefs',
    'rootId',
    PathRebaseKind.notAPath,
    'StorageRootId.name 枚举值（→ managed_files.root_id）。',
  ),
  PathRebaseColumn(
    'ManagedFileRefs',
    'relPath',
    PathRebaseKind.storedPath,
    '→ managed_files.rel_path，根下相对路径。',
  ),
  PathRebaseColumn(
    'ManagedFileIntake',
    'value',
    PathRebaseKind.storedPath,
    '账本待分类队列里属主账本列值的瞬时快照（StoredPath 文本形态，设备本地、排空即删）。',
  ),
  PathRebaseColumn(
    'SourceEntries',
    'relPath',
    PathRebaseKind.storedPath,
    '相对来源根的路径（`/` 分隔，整根一卷为 `.`），根由 source_id 给出。',
  ),
  PathRebaseColumn(
    'VideoPlaybackSettings',
    'secondarySubtitle',
    PathRebaseKind.documentsRooted,
    'F5b 副字幕来源（v183 由 video_books.secondary_subtitle_source 并入，BUG-1174 '
        '漏项的同一列），与 VideoBooks.subtitleSource 同款四态编码：外挂 = 裸绝对路径'
        '（多为 <documents>/video_subtitles/ 内部副本）/ embedded:<n> / off: / null。'
        '库内是 PathValueConverter(kSubtitleSourceShape)：外挂态存逻辑路径，换根改写由 '
        'fushi_core 路径列清单（kStoredPathColumns）驱动的 rewriteAllStoredPaths 完成，'
        '哨兵态原样。',
  ),
  PathRebaseColumn(
    'LnreaderStores',
    'indexUrl',
    PathRebaseKind.notAPath,
    '远端仓库索引 URL。',
  ),
  PathRebaseColumn(
    'LnreaderPlugins',
    'url',
    PathRebaseKind.notAPath,
    '远端插件脚本 URL（本地副本位置由插件 id 派生，不存库）。',
  ),
  PathRebaseColumn(
    'LnreaderPlugins',
    'iconUrl',
    PathRebaseKind.notAPath,
    '远端图标 URL。',
  ),
  PathRebaseColumn(
    'LnreaderPlugins',
    'storeUrl',
    PathRebaseKind.notAPath,
    '来源仓库的索引 URL。',
  ),
  PathRebaseColumn(
    'LnreaderPluginStorage',
    'valueJson',
    PathRebaseKind.notAPath,
    '插件自己的键值存储（插件写什么就是什么，Fushi 不当路径解析）。',
  ),
  PathRebaseColumn(
    'MediaPlayCoverage',
    'coverageJson',
    PathRebaseKind.notAPath,
    'IntervalCoverage 时间窗并集 JSON（毫秒区间），无路径。',
  ),
  PathRebaseColumn(
    'AiringCalendarCache',
    'episodesJson',
    PathRebaseKind.notAPath,
    '放送日历剧集列表 JSON（远端元数据与图片 URL），无本机路径。',
  ),
  PathRebaseColumn(
    'EpubSpreadCache',
    'matchesJson',
    PathRebaseKind.notAPath,
    '`{章序号: 与下一章成对}` JSON，无路径。',
  ),
  PathRebaseColumn(
    'GalgameCaptureMemories',
    'exeKey',
    PathRebaseKind.externalUserPath,
    '游戏 exe 的本机绝对路径（小写）作键：游戏装在用户自选位置，不在数据根内，'
        '换数据位置绝不能动。',
  ),
  PathRebaseColumn(
    'GalgameCaptureMemories',
    'memoryJson',
    PathRebaseKind.notAPath,
    'GalCaptureMemory JSON（音轨 / 文本线程指纹、文本处理管线、OCR 区域），无路径。',
  ),
  PathRebaseColumn(
    'GalgameLookupSurfaces',
    'exeKey',
    PathRebaseKind.externalUserPath,
    '规范化的游戏 exe 本机绝对路径作键：用户自选位置，不在数据根内。',
  ),
  PathRebaseColumn(
    'GalgameLookupSurfaces',
    'profileJson',
    PathRebaseKind.externalUserPath,
    'GalLookupSurfaceProfileV1 JSON：含游戏 exePath（与 exeKey 同一个用户自选的外部路径）'
        '与 exe 哈希、浮层模式与变体，不在数据根内。',
  ),
];

/// 各表定义文件（tables.dart、batch3_tables.dart）里**不承载文件系统路径**的 TextColumn：
/// 表类名 → 列 getter 名。身份键、标题 / 正文、枚举 / 编码值、远端 id、日期串之类，换数据
/// 位置时一律不改写。
///
/// 它与 [kPathRebaseColumns] 合起来是 TextColumn 的**显式全登记**：守卫要求每个 TextColumn
/// 恰好落在两者之一。以前只按列名正则（`path|dir|root|url|source|file|json`）挑出要登记的列，
/// 名字里不带这些词的路径列就悄悄漏掉（F5b 复审：`VideoPlaybackSettings.secondarySubtitle`
/// 存外挂副字幕绝对路径，正则认不出）。现在新加一个 TextColumn，不登记就红，没有「名字不像
/// 路径」这条后门。
///
/// 进这里的列名不许形似路径：名字带上述词的列即使不存路径，也要在 [kPathRebaseColumns]
/// 里逐列写处置与理由（`notAPath` 等）。初始名单是正则一直放过、迁移器从不改写的那批列，
/// 逐列按语义核过（如 `AudioCues.chapterHref` 是书内相对 href，
/// `FavoriteSentences.originLocator` 是在线条目 JSON，`TtsResumePoints.audioKey` 是音频缓存键，
/// 都不是本机路径）。
const Map<String, Set<String>> kPathFreeTextColumns = <String, Set<String>>{
  'MediaOpenHistory': <String>{'mediaType', 'mediaId'},
  'AnkiMappings': <String>{'label', 'model'},
  'SearchHistoryItems': <String>{'historyKey', 'searchTerm', 'uniqueKey'},
  'Audiobooks': <String>{
    'bookKey',
    'alignmentFormat',
    'healthKindRaw',
    'healthReason',
    'audiobookId',
  },
  'AudioCues': <String>{'bookKey', 'chapterHref', 'textFragmentId', 'cueText'},
  'SrtBooks': <String>{
    'uid',
    'title',
    'author',
    'bookKey',
    'language',
    'audiobookId',
  },
  'ReaderPositions': <String>{'bookUid'},
  'Bookmarks': <String>{'bookUid', 'label', 'bookTitle', 'chapterKey'},
  'ReadingStatistics': <String>{'title', 'dateKey'},
  'ReadingHourlyLogs': <String>{'dateKey', 'format'},
  'VideoWatchStatistics': <String>{'title', 'bookUid', 'dateKey'},
  'VideoHourlyLogs': <String>{'dateKey'},
  'ActivityEvents': <String>{
    'eventType',
    'mediaType',
    'title',
    'mediaKey',
    'dateKey',
  },
  'Preferences': <String>{'key'},
  'DictionaryMetadata': <String>{
    'name',
    'formatKey',
    'type',
    'languageOverride',
    'displayName',
  },
  'RemoteDictionaryMetadata': <String>{
    'hostId',
    'name',
    'type',
    'formatKey',
    'revision',
    'displayName',
    'localDisplayName',
  },
  'ClipboardHistory': <String>{'content'},
  'MediaTrackingMappings': <String>{
    'provider',
    'mediaType',
    'mediaKey',
    'mediaTitle',
    'kind',
    'subjectName',
    'progressMode',
  },
  'MediaTrackingSuggestions': <String>{
    'provider',
    'mediaType',
    'mediaKey',
    'subjectName',
    'subjectKind',
  },
  'MediaTrackingOutbox': <String>{'lastError'},
  'MediaTrackingIgnored': <String>{
    'mediaType',
    'mediaKey',
    'mediaTitle',
    'kind',
  },
  'MediaTrackingActivity': <String>{
    'provider',
    'mediaType',
    'mediaKey',
    'mediaTitle',
    'kind',
    'progressMode',
    'error',
  },
  'MediaTrackingRemoteEpisodes': <String>{
    'mediaKey',
    'groupKey',
    'seriesTitle',
    'title',
    'serverName',
  },
  'EpubBooks': <String>{
    'bookKey',
    'uid',
    'title',
    'author',
    'language',
    'format',
    'mangaReadingMode',
    'isbn',
  },
  'BookTags': <String>{'name'},
  'TagAssignments': <String>{'mediaKind', 'entryKey'},
  'Profiles': <String>{'name', 'uid'},
  'ProfileSettings': <String>{'category', 'key'},
  'MediaTypeProfiles': <String>{'mediaType'},
  'BookProfiles': <String>{'bookKey'},
  'LanguageProfiles': <String>{'languageTag'},
  'SyncBaselines': <String>{'assetKey', 'dimension'},
  'VideoBooks': <String>{
    'videoGroupingMode',
    'bookUid',
    'title',
    'language',
    'subtitleFormat',
  },
  'FavoriteWords': <String>{
    'expression',
    'reading',
    'glossary',
    'bookKey',
    'title',
    'dateKey',
    'sentence',
  },
  'FavoriteSentences': <String>{
    'id',
    'sentence',
    'bookTitle',
    'chapterLabel',
    'bookKey',
    'color',
    'dateKey',
    'expression',
    'reading',
    'originLocator',
  },
  'MiningStatistics': <String>{'dateKey'},
  'LookupMiningCounters': <String>{'bookKey', 'title', 'dateKey'},
  'MinedSentences': <String>{
    'expression',
    'reading',
    'glossary',
    'sentence',
    'documentTitle',
    'chapterLabel',
    'bookKey',
    'dateKey',
  },
  'MediaSources': <String>{
    'label',
    'mediaKind',
    'transport',
    'lastScanError',
    'videoGroupingMode',
  },
  'Series': <String>{'name'},
  'ShelfEntries': <String>{'mediaType', 'entryKey'},
  'MediaCollections': <String>{
    'name',
    'collectionType',
    'audioTrackId',
    'subtitleLanguage',
    'subtitleReleaseGroup',
    'origin',
    'organizeKey',
    'organizeAliases',
  },
  'MediaCollectionItems': <String>{'mediaType', 'entryKey'},
  'CollectionMemberTombstones': <String>{
    'collectionName',
    'collectionType',
    'mediaType',
    'entryKey',
    'organizeKey',
  },
  'FushiPairedPeers': <String>{'peerId', 'deviceName', 'token', 'lastSeenIp'},
  'BookTombstones': <String>{'bookKey'},
  'StatisticsTombstones': <String>{'title'},
  'BookTagMembershipTombstones': <String>{'itemKey', 'mediaType', 'tagName'},
  'BookCustomCss': <String>{'bookUid', 'content'},
  'SyncDeletionTombstones': <String>{'mediaType', 'itemKey', 'cloudFolderName'},
  'RevealedImages': <String>{'bookUid', 'imageKey'},
  'CollectionScrapeMeta': <String>{
    'subjectId',
    'title',
    'originalTitle',
    'summary',
    'airDate',
  },
  'VideoScrapeMeta': <String>{
    'bookUid',
    'subjectId',
    'title',
    'originalTitle',
    'summary',
    'airDate',
  },
  'CollectionRelations': <String>{'relationType', 'subjectId', 'title'},
  'ItemScrapeMeta': <String>{
    'mediaType',
    'entryKey',
    'subjectId',
    'title',
    'originalTitle',
    'summary',
    'airDate',
    'lockedFields',
  },
  'ItemImages': <String>{'mediaType', 'entryKey', 'kind'},
  'VideoMetadataWorks': <String>{
    'bookUid',
    'mediaType',
    'title',
    'originalTitle',
    'overview',
    'tagline',
    'premiereDate',
    'endDate',
    'contentRating',
    'status',
    'originalLanguage',
    'homepage',
    'episodeGroupId',
    'lockedFields',
  },
  'VideoMetadataSeasons': <String>{
    'title',
    'overview',
    'premiereDate',
    'endDate',
  },
  'VideoMetadataEpisodes': <String>{
    'bookUid',
    'title',
    'overview',
    'airDate',
    'anidbEpisodeNumber',
    'anidbMatchRating',
  },
  'VideoEpisodeBindingOverrides': <String>{'bookUid'},
  'VideoCollectionSectionOverrides': <String>{'bookUid', 'sectionKey'},
  'VideoMetadataPeople': <String>{
    'personKey',
    'name',
    'originalName',
    'biography',
    'birthday',
    'deathday',
    'placeOfBirth',
  },
  'VideoMetadataCharacters': <String>{
    'characterKey',
    'name',
    'originalName',
    'description',
  },
  'VideoMetadataProviderIdentities': <String>{
    'identityKey',
    'personKey',
    'characterKey',
    'provider',
    'externalId',
  },
  'VideoMetadataRawSnapshots': <String>{
    'identityKey',
    'snapshotKind',
    'locale',
    'etag',
  },
  'VideoMetadataTerms': <String>{'termKey', 'kind', 'name', 'normalizedName'},
  'VideoMetadataWorkTerms': <String>{'termKey'},
  'VideoMetadataCredits': <String>{
    'personKey',
    'characterKey',
    'creditKind',
    'roleName',
    'department',
    'job',
    'language',
    'providerCreditId',
  },
  'VideoMetadataImages': <String>{
    'personKey',
    'characterKey',
    'provider',
    'kind',
    'language',
    'sha256',
  },
  'VideoMetadataExtras': <String>{
    'extraKey',
    'bookUid',
    'kind',
    'title',
    'provider',
    'providerVideoId',
    'site',
    'language',
    'publishedAt',
  },
  'VideoSourceScrapeSettings': <String>{
    'providerOverride',
    'metadataLocale',
    'nfoPolicy',
    'imagePolicy',
  },
  'VideoSourceScrapeRuns': <String>{
    'scope',
    'status',
    'provider',
    'phase',
    'currentWorkTitle',
    'lastError',
  },
  'VideoSidecarArtifacts': <String>{
    'artifactKind',
    'sha256',
    'generatorVersion',
    'writePolicy',
  },
  'WebMineQueue': <String>{
    'bookUid',
    'videoKey',
    'href',
    'sentence',
    'cueSentence',
    'status',
    'error',
  },
  'PendingMineQueue': <String>{
    'expression',
    'reading',
    'status',
    'lastError',
    'originDeviceId',
  },
  'RemoteAudioBindings': <String>{
    'srtBookUid',
    'provider',
    'episodeId',
    'subtitleOrigin',
  },
  'VideoDownloadJobs': <String>{
    'jobId',
    'magnetUri',
    'torrentHash',
    'metadataProvider',
    'externalId',
    'mediaKind',
    'discoveryCategory',
    'title',
    'backendKind',
    'backendTaskId',
    'fingerprint',
    'category',
    'organizationPolicy',
    'subtitlePolicy',
    'lifecycle',
    'stage',
    'claimedBy',
    'lastError',
  },
  'VideoDownloadJobFiles': <String>{'jobId', 'kind', 'status', 'error'},
  'VideoDownloadJobSubtitles': <String>{
    'subtitleId',
    'jobId',
    'provider',
    'selectedSubtitleId',
    'language',
    'status',
    'error',
  },
  'VideoDownloadSubscriptions': <String>{
    'subscriptionId',
    'metadataProvider',
    'externalId',
    'mediaKind',
    'discoveryCategory',
    'title',
    'searchQuery',
    'mode',
    'backendKind',
    'fingerprint',
    'category',
    'organizationPolicy',
    'subtitlePolicy',
    'claimedBy',
    'lastError',
  },
  'VideoDownloadSubscriptionItems': <String>{
    'subscriptionId',
    'logicalItemKey',
    'torrentHash',
    'title',
    'jobId',
    'status',
    'error',
  },
  'Galgames': <String>{
    'id',
    'name',
    'language',
    'japaneseLocaleMode',
    'releaseDate',
  },
  'GalgameSources': <String>{'gameId', 'externalId'},
  'GalgameSessions': <String>{'gameId', 'dateKey', 'gameTitle'},
  'StudySegments': <String>{
    'uid',
    'deviceId',
    'mediaKind',
    'mediaKey',
    'format',
    'title',
    'dateKey',
  },
  'StudySegmentTombstones': <String>{'mediaKind', 'mediaKey'},
  'MangaExtensionStores': <String>{
    'name',
    'badgeLabel',
    'signingKey',
    'format',
    'etag',
    'lastModified',
    'lastError',
    'mediaKind',
  },
  'MangaExtensions': <String>{
    'packageName',
    'name',
    'versionName',
    'libVersion',
    'language',
    'apkSha256',
    'signerSha256',
    'mediaKind',
  },
  'MangaOnlineSources': <String>{
    'extensionPackage',
    'name',
    'language',
    'mediaKind',
  },
  'MangaSourcePreferences': <String>{
    'extensionPackage',
    'preferenceKey',
    'preferenceType',
  },
  'MangaTrustedSigners': <String>{'fingerprint', 'label', 'origin'},
  'MangaChapterStates': <String>{'bookUid', 'chapterKey'},
  'VideoFileSpecs': <String>{
    'videoCodec',
    'pixelFormat',
    'colorPrimaries',
    'colorTransfer',
    'colorSpace',
  },
  'UpdateFeedEntries': <String>{
    'entryId',
    'kind',
    'targetKey',
    'title',
    'subtitle',
  },
  'CollectionBookAliases': <String>{'localUid', 'remoteKey'},
  'AnidbFileIdentities': <String>{
    'episodeNumber',
    'romajiTitle',
    'kanjiTitle',
    'englishTitle',
    'episodeTitle',
    'episodeRomajiTitle',
    'episodeKanjiTitle',
    'otherEpisodes',
    'animeType',
  },
  'MangaReaderOverrides': <String>{'bookUid'},
  'VideoSubtitleGlossaries': <String>{'workKey'},
  'VideoSubtitleTextOverrides': <String>{
    'videoKey',
    'originalText',
    'editedText',
  },
  'MediaPrivacyFlags': <String>{'mediaKind', 'entryKey'},
  'MediaNsfwFlags': <String>{'mediaKind', 'entryKey'},
  'MediaLockedFlags': <String>{'mediaKind', 'entryKey'},
  'MediaLockCredentials': <String>{'credentialKey', 'verifier'},
  'LibraryOrganizeRuns': <String>{
    'domain',
    'trigger',
    'status',
    'providerName',
    'model',
    'error',
  },
  'LibraryOrganizeChanges': <String>{
    'kind',
    'collectionName',
    'collectionType',
    'organizeKey',
    'confidence',
  },
  'AiAgentSessions': <String>{'id', 'title', 'scene', 'originPeerId'},
  'AiAgentActions': <String>{
    'sessionId',
    'opId',
    'risk',
    'confirmation',
    'resultCode',
    'beforeText',
    'afterText',
    'undoStatus',
  },
  'WebBrowserHistory': <String>{'title'},
  'WebBrowserBookmarks': <String>{'uid', 'title'},
  'WebBrowserSessionTabs': <String>{'tabId', 'title'},
  'WebBrowserClosedTabs': <String>{'title'},
  'WebBrowserDownloads': <String>{'mimeType', 'state'},
  'MediaLinks': <String>{
    'fromKind',
    'fromKey',
    'relation',
    'toKind',
    'toKey',
    'role',
    'episodeRange',
    'confirmedBy',
    'reason',
  },
  'SchemaMigrationSegments': <String>{'segmentId', 'kind'},
  'ManagedFiles': <String>{'areaId', 'state', 'lastError'},
  'ManagedFileRefs': <String>{'ownerKind', 'ownerId'},
  'ManagedFileIntake': <String>{'ownerKind', 'ownerId', 'columnName'},
  'SourceEntries': <String>{
    'entryRole',
    'mediaType',
    'mediaUid',
    'unitSignature',
    'contentFp',
    'state',
  },
  'LibraryEnrichmentJobs': <String>{
    'unitType',
    'unitUid',
    'jobKind',
    'state',
    'inputSignature',
    'lastError',
    'claimedBy',
  },
  'VideoProgressRecords': <String>{'videoUid'},
  'AudiobookIdentities': <String>{
    'audiobookId',
    'textBinding',
    'bookKey',
    'srtUid',
    'progressKey',
  },
  'AudiobookProgressRecords': <String>{'progressKey'},
  'AudiobookPlaybackSettings': <String>{'progressKey'},
  'LnreaderStores': <String>{'name'},
  'LnreaderPlugins': <String>{'pluginId', 'name', 'site', 'lang', 'version'},
  'LnreaderPluginStorage': <String>{'pluginId', 'storageKey'},
  'VideoPlaybackSettings': <String>{'videoUid', 'audioTrackId', 'orientation'},
  'MediaPlayCoverage': <String>{'mediaType', 'mediaUid'},
  'TtsResumePoints': <String>{'bookKey', 'audioKey'},
  'AiringCalendarCache': <String>{'signature'},
  'UpdateFeedChecks': <String>{'feedKind'},
  'EpubSpreadCache': <String>{'bookId'},
};

/// Drift preferences（以及它在 profile_settings 里的每 Profile 快照副本）中承载路径的
/// 键。守卫比对 preferences_repository.dart 里的路径形 key 字面量。
/// **不是 const**：字体 key 必须经单一真相编码器 [dbSourcePrefKey] 生成，绝不硬编码
/// media_source 的私有 key 前缀格式（守卫 `test/media/db_source_pref_key_test.dart`）。
final List<PathRebasePref> kPathRebasePrefs = <PathRebasePref>[
  PathRebasePref(
    dbSourcePrefKey(kReaderSourcePersistedKey, 'font_catalog'),
    PathRebaseKind.documentsRooted,
    PathValueShape.fontCatalogJson,
    '自定义字体 catalog，path 落 <documents>/custom_fonts。无 PrefCodec tag。',
  ),
  PathRebasePref(
    dbSourcePrefKey(kReaderSourcePersistedKey, 'custom_fonts'),
    PathRebaseKind.documentsRooted,
    PathValueShape.fontListJson,
    '旧影子字体列表，path 落 <documents>/custom_fonts。',
  ),
  PathRebasePref(
    dbSourcePrefKey(kReaderSourcePersistedKey, 'app_ui_fonts'),
    PathRebaseKind.documentsRooted,
    PathValueShape.fontListJson,
    '同上（App UI 字体）。',
  ),
  PathRebasePref(
    dbSourcePrefKey(kReaderSourcePersistedKey, 'dict_fonts'),
    PathRebaseKind.documentsRooted,
    PathValueShape.fontListJson,
    '同上（词典字体）。',
  ),
  PathRebasePref(
    dbSourcePrefKey(kReaderSourcePersistedKey, 'video_sub_fonts'),
    PathRebaseKind.documentsRooted,
    PathValueShape.fontListJson,
    '同上（视频字幕字体）。',
  ),
  PathRebasePref(
    dbSourcePrefKey(kReaderSourcePersistedKey, 'game_lookup_fonts'),
    PathRebaseKind.documentsRooted,
    PathValueShape.fontListJson,
    '同上（游戏查词窗口字体）。',
  ),
  PathRebasePref(
    dbSourcePrefKey(kReaderSourcePersistedKey, 'floating_lyric_fonts'),
    PathRebaseKind.documentsRooted,
    PathValueShape.fontListJson,
    '同上（有声书悬浮字幕字体）。',
  ),
  PathRebasePref(
    dbSourcePrefKey(kReaderSourcePersistedKey, 'srs_card_fonts'),
    PathRebaseKind.documentsRooted,
    PathValueShape.fontListJson,
    '同上（复习 Fushi 卡片卡面字体）。',
  ),
  PathRebasePref(
    'local_audio_dbs',
    PathRebaseKind.supportRooted,
    PathValueShape.localAudioDbsJson,
    '内部副本 local_audio_<ts>.db 落 support 根；按**文件名**重挂（天然幂等），外部'
        '引用（BUG-483）原样保留。',
  ),
  PathRebasePref(
    'audio_source_configs',
    PathRebaseKind.supportRooted,
    PathValueShape.audioSourceConfigsJson,
    'typed 音频来源配置，仅 localAudio 条目带 path；必须与 local_audio_dbs 同步重挂，'
        '否则 AppModel 的 path 相等匹配会断（TODO-1171）。',
  ),
  PathRebasePref(
    'local_audio_db_path',
    PathRebaseKind.supportRooted,
    PathValueShape.bare,
    'BUG-1174 漏项：旧单库绝对路径。只要用户从未调过 setEntries，local_audio_dbs 为空'
        '时它仍被当回退读（local_audio_manager.dart:140-146）。与 local_audio_dbs 同款'
        '按文件名重挂。',
  ),
  PathRebasePref(
    'galgame_library',
    PathRebaseKind.documentsRooted,
    PathValueShape.legacyGalgameLibraryJson,
    'BUG-1174 漏项：v55 legacy 游戏库 JSON，其中 coverPath 指 <documents>/game_covers。'
        'v55 迁移刻意只读不删（回滚兜底，database.dart:1523-1526），所以存量数据里它'
        '还在。同条目的 exePath / workdir 是外部路径，作用域谓词天然跳过。',
  ),
  PathRebasePref(
    'video_remote_subtitle',
    PathRebaseKind.documentsRooted,
    PathValueShape.subtitleSourceMapJson,
    'BUG-1174 漏项（原调研清单未列出，实查补入）：远端/流媒体视频手选字幕来源 map，'
        'value 是 subtitleSource 四态编码，本地已下载态是 <documents>/video_subtitles '
        '下的绝对路径（jimaku_batch_dialog.dart:268 等）。与 video_books.subtitle_source '
        '同型，只是落在 KV 而非列上。',
  ),
  PathRebasePref(
    'video_remote_subtitle_files',
    PathRebaseKind.documentsRooted,
    PathValueShape.stringListMapJson,
    'Xt3RCTPKhX：远端视频按集记下的本机字幕档列表（`{集 key: [绝对路径...]}`），在线'
        '下载 / 手动导入的字幕落 <documents>/video_subtitles。不改写 → 迁移后播放页按'
        '「文件还在不在」过滤，本机字幕行整批消失。列表里若有用户外部路径，作用域'
        '谓词天然跳过。',
  ),
  PathRebasePref(
    'download_save_root',
    PathRebaseKind.documentsRooted,
    PathValueShape.bare,
    'BUG-1174 漏项：下载保存根。空串 = 用默认 <documents>/anime_downloads/content；'
        '用户第一次改设置时那个 documents 派生的默认值会被显式写进来。anime_downloads '
        '在搬移白名单里（会被物理搬走），不改写就指向不存在的旧位置。用户挑的外部盘不在'
        '旧根下 → 作用域谓词天然跳过。',
  ),
  PathRebasePref(
    'download_save_root_history',
    PathRebaseKind.documentsRooted,
    PathValueShape.jsonStringList,
    'BUG-1174 漏项：下载根历史（JSON 字符串数组），含被压栈的旧默认根；不改写 → 迁移后'
        '这些历史根下的老任务在下载页整批失认。',
  ),
  PathRebasePref(
    'video_download_backend_path_mappings',
    PathRebaseKind.externalUserPath,
    PathValueShape.none,
    'qBittorrent remoteRoot→localRoot 显式映射；localRoot 是用户/后端外部文件系统路径，'
        '与 MediaSources.rootPath 同语义，不能随 Fushi 应用数据根改写。',
  ),
  PathRebasePref(
    'video_mpv_shader_dir',
    PathRebaseKind.externalUserPath,
    PathValueShape.none,
    '用户本机 mpv 着色器目录，外部路径，不随数据根走。',
  ),
  PathRebasePref(
    'video_subtitle_series_dirs',
    PathRebaseKind.externalUserPath,
    PathValueShape.none,
    '0PZAhFd1RO：按系列记住的字幕文件夹（`{系列键: {dir, template?}}`），dir 是用户'
        '自己放整季字幕的外部目录，不在 Fushi 数据根下，跟着数据根改写只会把它改坏。',
  ),
  PathRebasePref(
    'audiobook_material_dirs',
    PathRebaseKind.externalUserPath,
    PathValueShape.none,
    '有声书素材库目录（JSON 字符串数组）。用户自己挑的字幕/正文库位置——通常是外接盘'
        '或下载目录，不在 Fushi 数据根下，跟着数据根改写只会把有效路径改坏。'
        '目录没了不影响已入库的书（素材在导入时已复制进书的存储），设置页按'
        'missingDirs 如实提示。',
  ),
  PathRebasePref(
    'manga_external_mokuro_path',
    PathRebaseKind.externalUserPath,
    PathValueShape.none,
    '系统安装的 mokuro 可执行文件路径，外部路径。',
  ),
  PathRebasePref(
    'manga_reading_direction',
    PathRebaseKind.notAPath,
    PathValueShape.none,
    '阅读方向枚举（dir 是 direction 不是 directory）。守卫的 key 正则刻意宽松、宁可'
        '多要求几条声明，也不放过一个真路径 key。',
  ),
  PathRebasePref(
    'active_profile_id',
    PathRebaseKind.notAPath,
    PathValueShape.none,
    '当前 Profile 的自增 id（撞正则是因为 profile 里含 file）。不是路径。',
  ),
  PathRebasePref(
    'profile_fallback_id',
    PathRebaseKind.notAPath,
    PathValueShape.none,
    '绑定临时切换前用户自选 Profile 的自增 id（撞正则是因为 profile 里含 file）。不是路径。',
  ),
  PathRebasePref(
    'work_profile_session',
    PathRebaseKind.notAPath,
    PathValueShape.none,
    '主进程此刻打开的作品会话（配置自增 id + 写入次数，撞正则是因为 profile 里含 file）。不是路径。',
  ),
  PathRebasePref(
    'local_audio_db_display_name',
    PathRebaseKind.notAPath,
    PathValueShape.none,
    '旧单库显示名（与 local_audio_db_path 同族），不是路径。',
  ),
  // BUG-5370：页面背景图键名不像路径（守卫的 key 正则扫不到），值却曾是
  // `<support>/page_backdrop/...` 的绝对路径——iOS 更新换容器后整批悬空。现在只存文件名、
  // 读时按当前目录拼；守卫按 kPageBackdropDeviceLocalPrefKeys 逐个要求在这里登记。
  // 各配置的停放副本（`<键>::<uid>`）同形同处置。
  PathRebasePref(
    kPageBackdropLandscapeImagePrefKey,
    PathRebaseKind.notAPath,
    PathValueShape.none,
    '页面背景横屏图：<support>/page_backdrop 里的文件名，读时按当前目录拼成路径，与根无关。'
    '早先写下的绝对路径由 ThemeNotifier 载入时按文件名改写（文件在目录里才改）。',
  ),
  PathRebasePref(
    kPageBackdropPortraitImagePrefKey,
    PathRebaseKind.notAPath,
    PathValueShape.none,
    '页面背景竖屏图：同横屏图，存文件名。',
  ),
  PathRebasePref(
    kPageBackdropModuleImagesPrefKey,
    PathRebaseKind.notAPath,
    PathValueShape.none,
    '按模块 / 页面的背景图 JSON（{层级 wire: {landscape, portrait}}），值同横屏图存文件名。',
  ),
  PathRebasePref(
    kPageBackdropSeedCachePrefKey,
    PathRebaseKind.notAPath,
    PathValueShape.none,
    '背景图取色缓存 `<图>|<mtime:size>|<种子>`：图按文件名比对，旧根路径不影响命中。',
  ),
];

/// 按 key 查处置；未登记返回 null。
PathRebasePref? pathRebasePrefFor(String key) {
  for (final PathRebasePref pref in kPathRebasePrefs) {
    if (pref.key == key) return pref;
  }
  return null;
}
