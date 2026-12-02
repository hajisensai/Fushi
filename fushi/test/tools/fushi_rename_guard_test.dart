// tests-for-changes: .github/workflows/**
// tests-for-changes: docs/agent/**
// tests-for-changes: docs/readme/**
// tests-for-changes: fushi/android/app/src/**
// tests-for-changes: fushi/ios/Runner.xcodeproj/**
// tests-for-changes: fushi/lib/**
// tests-for-changes: fushi/linux/**
// tests-for-changes: fushi/macos/Runner/Configs/**
// tests-for-changes: fushi/test/**
// tests-for-changes: fushi/tool/**
// tests-for-changes: fushi/windows/**
// tests-for-changes: native/fushi_torrent/**
// tests-for-changes: native/fushidicts/**
// tests-for-changes: packages/fushi_anki/lib/**
// tests-for-changes: packages/fushi_audio/lib/**
// tests-for-changes: packages/fushi_core/lib/**
// tests-for-changes: packages/fushi_dictionary/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_platform/lib/**
// tests-for-changes: packages/fushi_server/lib/**
// tests-for-changes: packages/fushi_torrent/**
// tests-for-changes: tool/**
// tests-for-changes: tools/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

// ---------------------------------------------------------------------------
// Fushi 改名收尾守卫：旧代号在**代码位**零残留（P6 系列批次的反向锁）。
//
// 扫描面：`lib/` + 六个内部 fushi_* 包的 `lib/`（vendored 第三方 fork 不扫——
// 不是我们的命名域）。逐文件用 [maskCommentsAndScriptLines] 把 Dart 注释 **和**
// 三引号串内嵌 JS/CSS 语料的注释都换成等长空白后再匹配：注释里的历史叙述
// （「旧名 hoshiReader…」）不算残留，字符串字面量与标识符才算。
//
// 白名单按「文件 + 模式」收口，一条一个理由；且带过期豁免检测——某条白名单
// 命中数归零（残留已被清掉/文件被删）时测试转红，逼着把这条豁免一起删掉，
// 防止白名单退化成永久盲区（同 m3e_design_system_static_test 的 allowlist 纪律）。
// ---------------------------------------------------------------------------

/// 一条被禁模式：老代号的代码位形态。
class _ForbiddenPattern {
  const _ForbiddenPattern({
    required this.name,
    required this.regex,
    this.allowed = const <String, String>{},
  });

  /// 报错用短名。
  final String name;

  /// 在剥掉注释后的源码上匹配。
  final RegExp regex;

  /// 豁免表：文件路径后缀（正斜杠归一）→ 理由。命中豁免文件的匹配不算违规，
  /// 但每条豁免必须仍有 ≥1 次命中（过期豁免检测）。
  final Map<String, String> allowed;
}

final List<_ForbiddenPattern> _forbidden = <_ForbiddenPattern>[
  _ForbiddenPattern(
    // P6-1：JS 桥全局已是 window.fushiReader。
    name: 'hoshiReader',
    regex: RegExp('hoshiReader', caseSensitive: false),
  ),
  _ForbiddenPattern(
    // W3：阅读器虚拟拦截域已是 fushi.local（纯运行时符号，每次页面加载现拼，
    // 无持久化形态）。
    name: 'hoshi.local',
    regex: RegExp(r'hoshi\.local', caseSensitive: false),
  ),
  _ForbiddenPattern(
    // W2-3：mediaIdentifier scheme 已是 fushi://book/ / fushi://srtbook/，
    // 存量行由 v73 迁移改写、override 封面 hash 文件名由启动清扫归位。
    name: 'hoshi://',
    regex: RegExp('hoshi://'),
    allowed: <String, String>{
      'lib/src/media/override_thumbnail_migration.dart':
          '按新 identifier 反推旧形态 hash 文件名的清扫输入（hoshi:// 前缀'
          '换回构造旧 key）。',
    },
  ),
  _ForbiddenPattern(
    // P6-3：setTtu*/getTtu* 访问器已换 setReader*/getReader*。
    name: 'setTtu/getTtu',
    regex: RegExp(r'\b(?:set|get)Ttu'),
  ),
  _ForbiddenPattern(
    // W2-1：阅读器源持久化键已是 'reader_fushi'（kReaderSourcePersistedKey），
    // 存量行由 v70 迁移改写（preferences/profile_settings/media_items 三处）。
    name: 'reader_ttu',
    regex: RegExp('reader_ttu'),
    allowed: <String, String>{
      'lib/src/media/override_thumbnail_migration.dart':
          'BUG-1317 前 legacy 封面文件名烧入的历史源键（reader_ttu 当年的'
          '字面量永远不变），清扫反推旧 hash 名的必要输入。',
    },
  ),
  _ForbiddenPattern(
    // W2-1：pref shortKey 的死前缀 ttu_ 已剥除（'ttu_font_size' → 'font_size'
    // 等 27 键），存量由 v70 迁移改写。引号锚定只抓字符串字面量形态；负向前瞻
    // 放行冻结身份模块 ttu_sanitize.dart 的相对 import（bookKey 编码本体，
    // ~ttu-star~ 哨兵落盘，勿改）。
    name: "'ttu_ shortKey 前缀",
    regex: RegExp(r"'ttu_(?!sanitize\.dart')"),
    allowed: <String, String>{
      'packages/fushi_core/lib/src/database/database_prefs_media.part.dart':
          '历史 SQL 列名 ttu_book_id：legacy bookmarks_<int> 偏好的兼容读取'
          '（migrateLegacyBookmarkPreferences，BookmarkRepository 载入期调用）'
          '按列存在性守卫，只认这个旧列名。',
    },
  ),
  _ForbiddenPattern(
    // W2-1：ttu 词首 camel 符号（ttuFontSize 等 22 个 getter → reader*、
    // ttuRegex → readerRegex、ttuCharOffset → exactCharOffset）。冻结的
    // TtuProgress/sanitizeTtuFilename 是词中 Ttu 形态，刻意不匹配。
    name: 'ttu*-camel 符号',
    regex: RegExp(r'\bttu[A-Z]'),
    allowed: <String, String>{
      'packages/fushi_core/lib/src/database/database_prefs_media.part.dart':
          "legacy 书签 JSON 的 'ttuBookId' wire 键及其局部变量（God 拆分后"
          '移居此 part 的迁移代码），命名跟随冻结 wire 本名。',
    },
  ),
  _ForbiddenPattern(
    // P6-4b：Sasayaki* → SubtitleRematch*/sentenceAudio*；W2-2：四个持久化冻结
    // 点全解冻（sasayaki:// scheme / sasayakiColor JSON 键 /
    // custom_theme_sasayaki_color 偏好键 → fushi_core v71 迁移改写；
    // {sasayaki-audio} handlebars 别名 → BaseAnkiRepository 载入期迁移改写）。
    name: 'sasayaki',
    regex: RegExp('sasayaki', caseSensitive: false),
    allowed: <String, String>{
      'packages/fushi_anki/lib/src/base_anki_repository.dart':
          "'{sasayaki-audio}' handlebars 旧别名：loadSettings 载入期一次性改写"
          '为 {sentence-audio} 的迁移输入（SharedPreferences 无版本阶梯，'
          '载入期改写即迁移通道）。',
    },
  ),
  _ForbiddenPattern(
    // P6-4a：torrent DTO 前缀 Ht* → Ft*。
    name: 'Ht*-DTO 前缀',
    regex: RegExp(r'\bHt[A-Z]'),
  ),
  _ForbiddenPattern(
    // P2-1：applicationId/MethodChannel 已切 app.fushi.reader。
    name: 'app.hibiki.reader',
    regex: RegExp(r'app\.hibiki\.reader'),
    allowed: <String, String>{
      'lib/src/migration/migration_target_channel.dart':
          'kHibikiPackageName 迁移常量：Fushi 侧探测/拉起/卸载旧包（老包身份是'
          '迁移链的事实，不随改名走）。消费方一律引用该常量，不再落新字面量。',
    },
  ),
  _ForbiddenPattern(
    // 云同步改名：同步根已是 fushi-data。
    name: 'hibiki-data',
    regex: RegExp('hibiki-data'),
    allowed: <String, String>{
      'lib/src/sync/sync_utils.dart':
          'kLegacySyncRootFolderName：五个远端后端做 hibiki-data → fushi-data '
          '一次性改名迁移时识别旧根用，旧字面量必须保留。消费方引用常量。',
    },
  ),
  _ForbiddenPattern(
    // W2-4：导出目录已是 fushiExport（export_directory.dart），存量旧目录由
    // prepareExportDirectoryAt 启动就地改名。
    name: 'hibikiExport',
    regex: RegExp('hibikiExport', caseSensitive: false),
    allowed: <String, String>{
      'lib/src/storage/export_directory.dart':
          'kLegacyExportDirectoryName：启动就地改名迁移的旧目录名输入。',
    },
  ),
  _ForbiddenPattern(
    // W9-1：hibiki **词首小写** camel 符号族（hibikiBooksProvider /
    // hibikiDatabaseProvider / hibikiMd3* / hibikiAnki* / hibikiLapis* /
    // hibikiTest* 等 31 个）→ fushi*。上面的 'Hibiki*-类名族' 要求大写 H，
    // 这一族整整一年没有任何禁模式盖到 —— 文件名和类名都改成 Fushi* 了，
    // 文件里的 hibikiXxx 标识符却原样留着，终局门全绿也照样漏。
    name: 'hibiki*-camel 运行时符号族',
    regex: RegExp(r'\bhibiki[A-Z]'),
    allowed: <String, String>{
      'lib/src/storage/export_directory.dart':
          'kLegacyExportDirectoryName：启动就地改名迁移的旧目录名输入。',
      'lib/src/models/audio_source_config.dart':
          "AudioSourceKind.fromWireName 的旧 wireName 兼容别名 'hibikiRemote'："
          '音频源配置以 JSON 落偏好、无版本阶梯，载入期认旧值即迁移通道。',
    },
  ),
  _ForbiddenPattern(
    // W9-2：注入/扩展侧 JS 全局族已是 __fushi*（33 个符号）。纯运行时符号，
    // 每次注入现拼，无持久化形态，故无白名单。
    name: '__hibiki* JS 全局族',
    regex: RegExp('__hibiki'),
  ),
  _ForbiddenPattern(
    // W9-3：注入 CSS 自定义属性已是 --fushi-*（radius-card / card-bg-rgb /
    // card-bg-alpha / wheel-speed）。同为现拼的运行时名，无白名单。
    name: '--hibiki- CSS 变量族',
    regex: RegExp('--hibiki-'),
  ),
  _ForbiddenPattern(
    // W9-4：云端资产扩展名写侧已是 .fushi*。**读侧仍须认旧名** —— 云根迁移只
    // 改根文件夹名、内容原样保留，用户云上全是 Hibiki 时代写下的旧后缀资产，
    // 只认新后缀 = 远端词典/有声书/聚合状态在用户眼里凭空消失。故白名单精确
    // 圈定三个持有兼容读入口的文件，其余任何地方冒出旧后缀都算残留。
    name: '.hibiki* 资产扩展名',
    regex: RegExp(r'\.hibiki[a-z]+'),
    allowed: <String, String>{
      'lib/src/sync/sync_orchestrator.dart':
          'kLegacySyncAudiobookAssetName / _legacyDictionaryAssetSuffix / '
          '_legacyLocalAudioAssetSuffix：写新读旧的兼容读入口。',
      'packages/fushi_engine/lib/sync/aggregate_sync_service.dart':
          '_legacyAggregateAssetSuffix：每设备聚合快照的兼容读入口。',
      'lib/src/sync/sync_compare_dialog.dart':
          'legacySuffix：远端词典对比的兼容读分支（与 orchestrator 同源口径）。',
    },
  ),
  _ForbiddenPattern(
    // Phase 3：Windows 单实例互斥体已是 FushiSingleInstanceMutex。
    name: 'HibikiSingleInstanceMutex',
    regex: RegExp('HibikiSingleInstanceMutex'),
  ),
  _ForbiddenPattern(
    // P6-5：pub 包体系已是 fushi / fushi_*（也覆盖 package:hibiki_core 等旧内部包）。
    name: 'package:hibiki',
    regex: RegExp('package:hibiki'),
  ),
  _ForbiddenPattern(
    // W5：JS 运行时 camel 符号族已是 fushi*/Fushi*（window.fushiSelection、
    // fushiCaret、__fushi* 内部符号、[FushiVN]/[FushiInit] log tag、陈旧
    // HoshiDicts/HoshiLookupResult 引擎类引用等）。W2-3 后 hoshi://book/
    // 解析器（_fushiBookKeyPattern / _parseFushiBookKey）也已随格式改名。
    name: 'hoshi*-camel 运行时符号族',
    regex: RegExp('[Hh]oshi[A-Z]'),
  ),
  _ForbiddenPattern(
    // W5：注入 CSS 变量/类/data-属性/Highlight registry 名已是
    // --fushi-*/.fushi-*/data-fushi-*（每次注入现拼，无持久化形态）。
    name: 'hoshi- CSS/DOM 词根',
    regex: RegExp('hoshi-'),
  ),
  _ForbiddenPattern(
    // W5：snake 运行时名（JS handler/ValueKey/DOM id/词典媒体缓存文件前缀）
    // 已是 fushi_*。白名单法逐段列举（hoshi_books / hoshi_anki_settings /
    // google_drive_hoshi_compat 在下面各有独立禁模式与迁移白名单）。
    name: 'hoshi_* snake 运行时名',
    regex: RegExp(
      r'hoshi_(?:content_ready|lyrics_ready|progress|play_bar'
      r'|webview|lyrics_mode_toggle|shell_|dict_|audio_css)',
    ),
  ),
  _ForbiddenPattern(
    // W2-7：书库目录已是 fushi_books（books_directory.dart 启动就地改名 +
    // fushi_core v72 库内路径改写 + 备份归档前缀写侧切新）。
    name: 'hoshi_books',
    regex: RegExp('hoshi_books'),
    allowed: <String, String>{
      'packages/fushi_engine/lib/foundation/storage_area.dart':
          'kLegacyBooksDirectoryName：书库区域的存量旧名（启动就地改名的输入；'
          '改名失败留在旧名时数据根搬迁 / 存储页 / 证据探测仍须认它）。',
      'lib/src/sync/backup_service.dart':
          '_legacyBooksPrefix：旧 Hibiki 归档书树前缀的读侧回退'
          '（archiveBooksPrefix），跨版本归档契约。',
    },
  ),
  _ForbiddenPattern(
    // W2-7：Hoshi 共享空间功能已删，残留偏好行由 v72 迁移清掉（v72 及更早的阶梯
    // 已随最低 schema 门槛 v75 删除，旧字面量不再有合法落点）。
    name: 'google_drive_hoshi_compat',
    regex: RegExp('google_drive_hoshi_compat'),
  ),
  _ForbiddenPattern(
    // W2-7：Anki 设置 SharedPreferences 键已是 fushi_anki_settings，存量由
    // SharedPreferencesAnkiSettingsStore.read 载入期搬键（设置主存储已迁 Drift，
    // SP 只剩迁移输入）。
    name: 'hoshi_anki_settings',
    regex: RegExp('hoshi_anki_settings'),
    allowed: <String, String>{
      'packages/fushi_anki/lib/src/anki_settings_store.dart':
          'legacySettingsKey：载入期搬键 / 一次性迁 Drift 的旧键输入'
          '（SharedPreferences 无版本阶梯，载入期搬移即迁移通道）。',
    },
  ),
  _ForbiddenPattern(
    // W5：Apple 端阅读器资源 scheme 已是 fushi-reader（纯运行时 URL scheme，
    // 注册与拦截两侧同引 ReaderCustomFontCss.kReaderResourceScheme 常量）。
    name: 'hibiki-reader-scheme',
    regex: RegExp('hibiki-reader'),
  ),
  _ForbiddenPattern(
    // 用户可见的**导出文件名**（备份包 / 日志分享）已是 fushi-*。这些是纯写侧
    // 建议名：读侧从不按文件名识别（备份导入只过滤 `zip` 扩展名，归档内容识别走
    // `_findDbEntry` 的 fushi.db/hibiki.db 双认），所以没有兼容读入口需要白名单，
    // 任何地方再冒出旧名都是残留——而且是用户直接看得见的那种。
    //
    // 只圈用户看得见的形态：`hibiki-backup`（连字符=文件名形态）与两个日志名。
    // **不**含 `hibiki_backup_` 这类 systemTemp 目录前缀——那是进程内不可见的
    // 临时名，全仓还有 ~20 个同族前缀，混进来这条规则就名不副实了。
    name: 'hibiki-* 用户可见导出文件名',
    regex: RegExp(r'hibiki-backup|hibiki_(?:debug|error)_log'),
  ),
  _ForbiddenPattern(
    // 制卡产物落进 Anki collection.media 的**文件名前缀**已是 fushi_*：
    // `fushi_cover_`（封面 / {card-image} / {video-clip}）、`fushi_audio_`（词与
    // 句音频）、`fushi_dict_`（词典外字缓存名，三端原样当 media 名）、
    // `fushi_media_`（prefix 被 sanitize 成空串时的兜底）。
    //
    // 读侧从不按前缀识别媒体——去重走「全量列举 + 同大小才算 sha256 + 删前逐字节
    // 复核」，删除按记录的确切文件名，AnkiDroid staging 只看是否在 systemTemp 下。
    // 所以没有任何兼容读入口需要白名单，旧名再冒出来纯属残留，而且是用户在 Anki
    // 媒体库里直接看得见的那种（iOS/AnkiMobile 连词典外字名都原样进 /media/ URL）。
    //
    // **与上一条不同**：这条按词根圈，不是按用途圈，因此比「进得了 Anki 的媒体名」
    // 过火——`hibiki_dict_` 会连带命中任何同前缀的 systemTemp 目录名，哪怕它跟
    // Anki 毫无关系。这不是疏漏而是取舍：四个词根都太特征化，收窄成
    // `hibiki_dict_[0-9a-f]{40}` 这种形态匹配只会让守卫变脆且读不懂，多报好过漏报。
    //
    // 代价已经付过一次：同步侧的 `hibiki_dict_export`（local_library_host_service）
    // 与 `hibiki_dict_in`（fushi_sync_server）本与制卡无关，因撞这个词根被一并改成
    // fushi_，所以这里不需要为它们开白名单。将来再撞上同词根的无关临时名，**优先
    // 跟着改名**（它们都是纯 createTemp 前缀，无消费方，零风险），不要加白名单——
    // 白名单在本文件的语义是「迁移必须读旧名」，临时名套不上那个理由。
    //
    // 反过来，`hibiki_` 后不是这四个词之一的临时名（制卡链路上还有若干）**不**被本
    // 条覆盖，它们的对外名在上传时被 fushiAnkiMediaFilenameForBytes 按字节重算成
    // `<prefix><sha256>.<ext>`，用户看不到，不构成本条要防的回退。
    name: 'hibiki_* Anki 媒体文件名前缀',
    regex: RegExp(r'hibiki_(?:cover|dict|media|audio)_'),
  ),
  _ForbiddenPattern(
    // 类名族清算：Hibiki* → Fushi*（HibikiDatabase/HibikiToast/_HibikiCardState
    // 等词首形态，含 _$Hibiki* 生成类）。
    name: 'Hibiki*-类名族',
    regex: RegExp(r'(?<![A-Za-z0-9])Hibiki[A-Z]'),
  ),
  _ForbiddenPattern(
    // W4：含 hibiki/hoshi 文件名的 Dart 文件已 git mv 成 fushi 形态，词中内嵌
    // 类名（ReaderFushiPage/MangaFushiSource 等当年的 `\w+Hibiki[A-Z]\w*`）
    // 同批改毕。负向前瞻放行三个命名跟随冻结本名的符号：
    // kHibikiPackageName（旧包身份迁移常量，见 app.hibiki.reader 白名单理由）、
    // legacyHibikiDatabaseFileName（旧库文件名迁移常量，见 hibiki.db 白名单）、
    // runningHibikiProcesses（update-handoff 旧 wire 键读侧回退，见同名禁模式）。
    // 词尾内嵌小写形态（tagIncludeHibiki JSON 键族、邻接局部量
    // isHibiki/hadHibiki）是冻结 wire/持久化邻接命名，刻意不匹配。
    // （原先并列的 AudioSourceKind.hibikiRemote 已由 W9-6 改名 fushiRemote，
    // 其旧 wireName 只活在 fromWireName 的兼容别名里。）
    name: '词中 Hibiki 内嵌类名',
    regex: RegExp(
      r'[A-Za-z0-9_]Hibiki(?!PackageName\b|DatabaseFileName\b|Processes\b)'
      r'[A-Z]',
    ),
  ),
  _ForbiddenPattern(
    // W2-6：update-handoff JSON wire 键已是 'runningFushiProcesses'（写侧只写
    // 新键）；旧键只允许活在读侧回退（真实跨版本 wire：hibiki→fushi 更新桥时代
    // 的旧二进制写 marker、新版读，清理条件锚在 update_handoff.dart 注释）。
    name: 'runningHibikiProcesses',
    regex: RegExp('runningHibikiProcesses'),
    allowed: <String, String>{
      'lib/src/utils/misc/update_handoff.dart':
          'fromJson 的旧键读侧回退：旧 Hibiki 过渡版写的 marker 在升级后由新版'
          '读取，是唯一会见到旧键的窗口；写侧只写新键。',
    },
  ),
  _ForbiddenPattern(
    // W2-5：Magpie 配置 profile 名前缀已是 'Fushi: '
    // （kMagpieFushiProfilePrefix）；存量 'Hibiki: ' 条目由启动对账
    // （magpieConfigWithLegacyProfilePrefixRenamed）就地改名。
    name: "'Hibiki: ' Magpie 前缀",
    regex: RegExp("'Hibiki: '"),
    allowed: <String, String>{
      'lib/src/mining/magpie_upscaling.dart':
          'kMagpieLegacyProfilePrefix：启动就地改名迁移的旧前缀输入，只允许'
          '该改名函数消费。',
    },
  ),
  _ForbiddenPattern(
    // W1：SQL 表 hibiki_paired_peers 已在 v69 迁移改名 fushi_paired_peers；v69 步
    // 已随最低 schema 门槛 v75 删除，旧表名不再有合法落点。
    name: 'hibiki_paired_peers',
    regex: RegExp('hibiki_paired_peers'),
  ),
  _ForbiddenPattern(
    // W1：主库文件已是 fushi.db（fushiDatabaseFileName）。旧文件名只允许活在
    // 「识别旧数据」的代码里：开库前拒绝只有旧库的目录 + 老归档条目名回退。
    name: 'hibiki.db',
    regex: RegExp(r'hibiki\.db'),
    allowed: <String, String>{
      'packages/fushi_core/lib/src/database/database.dart':
          'legacyHibikiDatabaseFileName 常量：_openDb 打开任何连接前识别只有 '
          'hibiki.db 的改名前目录并抛 UnsupportedLegacySchemaException（不再'
          '改名迁移）；存储页仍按它识别改名前的快照残留供清理。',
      'lib/src/migration/migration_manifest.dart':
          '_dbEntryNames 的 legacy 候选：老 Hibiki app 导出的迁移归档条目名'
          '（wire 冻结），读旧归档必需。',
    },
  ),
];

// ---------------------------------------------------------------------------
// W6/W8：native 目录、残余构建标识与应用目录改名（native/hibiki_torrent→native/fushi_torrent、
// native/hoshidicts→native/fushidicts + 内层 hoshidicts_{src,include,external}→
// fushidicts_*）。这组禁的是**路径/构建标识形态**，与上面的代码位组不同：
// 扫描面覆盖构建脚本、workflow、docs/agent、native 自树、包与测试，注释**也算**
// （路径引用大多活在注释里，注释里的旧路径同样把人带去不存在的目录）。
//
// 刻意不禁（不是路径形态，是冻结契约/上游对照面）：
//   * `.hoshidicts_1` 磁盘分片名（词典持久化契约）；
//   * fushi.iss 的 [InstallDelete] 里的旧名产物（hibiki.exe /
//     hibiki_torrent_ffi.dll / hoshidicts_ffi.dll 等）——那正是"删掉旧名"这件事
//     本身，旧字面量是必要输入。
// （W9-7 已清掉本清单原有的三条：静态库 target hoshidicts→fushidicts、公共头
//  子目录 fushidicts_include/hoshidicts/→fushidicts/ 与公共头 hoshidicts.h、
//  workflow 文件名 native-hoshidicts-gate.yml→native-fushidicts-gate.yml；
//  C++ 命名空间 hoshi::→fushi::、HOSHI_*→FUSHI_* 宏同批。）
// 豁免（不进扫描面）：docs/bugs|specs|reviews|plans 历史文档、
// native/fushidicts/UPSTREAM.md（上游出处 + 新旧对照表，见下方自证测试）、
// fushidicts_external/ vendored pristine 树、构建产物目录、git 历史。
// ---------------------------------------------------------------------------

final List<_ForbiddenPattern> _forbiddenPathForms = <_ForbiddenPattern>[
  _ForbiddenPattern(
    name: 'native/hibiki_torrent 路径',
    regex: RegExp(r'native[/\\]hibiki_torrent'),
  ),
  _ForbiddenPattern(
    name: 'packages/hibiki_torrent 路径',
    regex: RegExp(r'packages[/\\]hibiki_torrent'),
  ),
  _ForbiddenPattern(
    name: 'native/hoshidicts 路径',
    regex: RegExp(r'native[/\\]hoshidicts'),
  ),
  _ForbiddenPattern(
    name: 'hoshidicts_{src,include,external,build} 目录名',
    regex: RegExp('hoshidicts_(?:src|include|external|build)'),
  ),
  _ForbiddenPattern(
    name: 'HOSHI_ROOT/HOSHI_SRC CMake 变量',
    regex: RegExp('HOSHI_(?:ROOT|SRC)'),
  ),
  _ForbiddenPattern(name: 'hoshi-tests CI 构建目录', regex: RegExp('hoshi-tests')),
  _ForbiddenPattern(
    name: 'add_hoshi_test ctest 注册函数',
    regex: RegExp('add_hoshi_test'),
  ),
  _ForbiddenPattern(
    name: 'HIBIKI_TORRENT_LIB 测试环境变量',
    regex: RegExp('HIBIKI_TORRENT_LIB'),
  ),
  _ForbiddenPattern(
    // W8：应用目录已整体 git mv 为 fushi/（原 hibiki/）。禁「hibiki/<应用一级
    // 子目录>」路径形态（正/反斜杠都算）。子目录白名单式锚定让 reader_hibiki/、
    // video_hibiki/（part 目录真实符号）、app.hibiki/*（method channel）、
    // GitHub 仓库名 hajisensai/hibiki/releases、~/dev/hibiki/（Mac 克隆根）等
    // 非应用目录词天然不命中；本机仓库根 vs_claude_code/hibiki/ 由负向后顾放行。
    // 历史档案（docs/bugs|reviews|plans|specs、fushi/docs/*）与冻结身份词
    // （hibiki.git 远端裸库名、hibiki-*.apk 资产名等无斜杠形态）不在命中面。
    name: 'hibiki/<app 子目录> 路径',
    regex: RegExp(
      r'(?<!vs_claude_code[/\\])hibiki[/\\](?:lib\b|test|tool\b|'
      r'assets|android|ios\b|macos|windows|linux|integration_test|pubspec|'
      r'i18n|CLAUDE\.md|build\b|docs\b)',
    ),
    allowed: <String, String>{
      // 判据只此一份：history-guard.yml 的步骤与本机 pre_push_check 都跑这个脚本
      // （后者从 workflow 步骤读命令行），别处不许再抄这条路径。
      'tool/history_guard.sh':
          '识别 2026-11-01 重写前旧历史的标记：旧历史里 app 目录还叫 hibiki/，'
          '生成的 hibiki/lib/i18n/strings.g.dart 必须按原路径写才认得出。',
    },
  ),
];

/// 路径形态组的扫描根（相对 `fushi/`；目录或单文件皆可）。
const List<String> _pathFormScanRoots = <String>[
  '../.github/workflows',
  '../native/fushi_torrent',
  '../native/fushidicts',
  '../packages/fushi_torrent',
  '../packages/fushi_dictionary',
  '../docs/agent',
  '../docs/readme',
  '../tool',
  '../tools',
  '../CLAUDE.md',
  '../README.md',
  '../README.zh-CN.md',
  'CLAUDE.md',
  'lib',
  'test',
  'tool',
  'windows',
  'linux',
  'android/app/build.gradle',
  'android/app/src',
  'ios/Runner.xcodeproj',
  'macos/Runner/Configs',
];

/// 只读文本类扩展（避免撞上二进制夹具/产物）。
const Set<String> _pathFormScanExtensions = <String>{
  '.dart',
  '.yaml',
  '.yml',
  '.md',
  '.gradle',
  '.ps1',
  '.sh',
  '.bat',
  '.py',
  '.mjs',
  '.js',
  '.cmake',
  '.txt',
  '.h',
  '.hpp',
  '.cpp',
  '.cc',
  '.pbxproj',
  '.xcconfig',
  '.kt',
  '.java',
  '.swift',
};

bool _pathFormExcluded(String normalizedPath) {
  // vendored pristine 树 / 构建产物 / 工具缓存不属于我们的命名域。
  for (final String segment in <String>[
    '/fushidicts_external/',
    '/.dart_tool/',
    '/build/',
    '/prebuilt/',
    '/.git/',
  ]) {
    if (normalizedPath.contains(segment)) return true;
  }
  // 上游出处 + 新旧对照表（存活性由下方自证测试守着）。
  if (normalizedPath.endsWith('native/fushidicts/UPSTREAM.md')) return true;
  // 本守卫自身（禁模式字面量所在地）。
  if (normalizedPath.endsWith('test/tools/fushi_rename_guard_test.dart')) {
    return true;
  }
  return false;
}

Iterable<File> _pathFormScanFiles() sync* {
  for (final String root in _pathFormScanRoots) {
    final FileSystemEntityType type = FileSystemEntity.typeSync(root);
    if (type == FileSystemEntityType.file) {
      yield File(root);
      continue;
    }
    expect(
      type,
      FileSystemEntityType.directory,
      reason: '路径形态扫描根缺失：$root（目录被改名/移动了？）',
    );
    yield* Directory(root).listSync(recursive: true).whereType<File>().where((
      File f,
    ) {
      final String path = _normalize(f.path);
      final int dot = path.lastIndexOf('.');
      final String ext = dot >= 0 ? path.substring(dot) : '';
      return _pathFormScanExtensions.contains(ext);
    });
  }
}

/// 扫描根（相对 `fushi/`，即 flutter test 的 cwd）。
const List<String> _scanRoots = <String>[
  'lib',
  '../packages/fushi_engine/lib',
  '../packages/fushi_server/lib',
  '../packages/fushi_core/lib',
  '../packages/fushi_dictionary/lib',
  '../packages/fushi_anki/lib',
  '../packages/fushi_audio/lib',
  '../packages/fushi_platform/lib',
  '../packages/fushi_torrent/lib',
];

String _normalize(String path) => path.replaceAll('\\', '/');

/// `lib/...` / `../packages/<pkg>/lib/...` 形式的归一路径（白名单键的基准）。
String _guardPath(String rootSpec, String filePath) {
  final String normalized = _normalize(filePath);
  final String marker = _normalize(rootSpec).replaceFirst('../', '');
  final int idx = normalized.indexOf(marker);
  return idx >= 0 ? normalized.substring(idx) : normalized;
}

int _lineOf(String source, int offset) =>
    '\n'.allMatches(source.substring(0, offset)).length + 1;

void main() {
  // 每个文件只做一次注释剥离，缓存给两个测试复用（guardPath → masked source）。
  final Map<String, String> maskedByGuardPath = <String, String>{};

  setUpAll(() {
    for (final String root in _scanRoots) {
      final Directory dir = Directory(root);
      expect(dir.existsSync(), isTrue, reason: '扫描根缺失：$root（包被改名/移动了？）');
      for (final File f
          in dir
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart'))) {
        maskedByGuardPath[_guardPath(root, f.path)] =
            maskCommentsAndScriptLines(f.readAsStringSync());
      }
    }
  });

  test('旧代号在代码位（剥注释后）零残留', () {
    final List<String> violations = <String>[];
    for (final _ForbiddenPattern pattern in _forbidden) {
      for (final MapEntry<String, String> entry in maskedByGuardPath.entries) {
        final String guardPath = entry.key;
        if (pattern.allowed.keys.any(
          (String suffix) => guardPath.endsWith(suffix),
        )) {
          continue; // 豁免文件；其存活性由下面的过期检测负责。
        }
        final String masked = entry.value;
        for (final RegExpMatch m in pattern.regex.allMatches(masked)) {
          violations.add(
            '[${pattern.name}] $guardPath:${_lineOf(masked, m.start)} '
            '→ ${m.group(0)}',
          );
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason:
          '发现旧代号代码位残留（注释不算；如属冻结契约请按文件+模式加白名单并写理由）：\n'
          '${violations.join('\n')}',
    );
  });

  test('白名单无过期豁免（残留清掉后必须同步删豁免条目）', () {
    final List<String> stale = <String>[];
    for (final _ForbiddenPattern pattern in _forbidden) {
      for (final MapEntry<String, String> entry in pattern.allowed.entries) {
        final Iterable<String> masked = maskedByGuardPath.entries
            .where((MapEntry<String, String> e) => e.key.endsWith(entry.key))
            .map((MapEntry<String, String> e) => e.value);
        if (masked.isEmpty) {
          stale.add('[${pattern.name}] ${entry.key}（文件不存在）');
          continue;
        }
        if (!masked.any(pattern.regex.hasMatch)) {
          stale.add('[${pattern.name}] ${entry.key}（已无命中）');
        }
      }
    }
    expect(
      stale,
      isEmpty,
      reason:
          '白名单条目已无真实命中，请删除对应豁免（防止白名单退化成盲区）：\n'
          '${stale.join('\n')}',
    );
  });

  test('W6：旧 native 路径/构建标识零残留（构建脚本+workflow+docs+测试，注释也算）', () {
    final List<String> violations = <String>[];
    for (final File f in _pathFormScanFiles()) {
      final String path = _normalize(f.path);
      if (_pathFormExcluded(path)) continue;
      final String source = f.readAsStringSync();
      for (final _ForbiddenPattern pattern in _forbiddenPathForms) {
        if (pattern.allowed.keys.any(
          (String suffix) => path.endsWith(suffix),
        )) {
          continue; // 文件 + 模式豁免；存活性由下面的 W6 过期检测负责。
        }
        for (final RegExpMatch m in pattern.regex.allMatches(source)) {
          violations.add(
            '[${pattern.name}] $path:${_lineOf(source, m.start)} '
            '→ ${m.group(0)}',
          );
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason:
          '发现旧 native 路径/构建标识残留（W6 已改名 native/fushi_torrent、'
          'native/fushidicts + fushidicts_{src,include,external}；历史文档走 '
          'docs/bugs|specs|reviews|plans，不该出现在这些活跃面里）：\n'
          '${violations.join('\n')}',
    );
  });

  test('W6 白名单无过期豁免（文件 + 模式豁免仍有真实命中）', () {
    final List<File> files = _pathFormScanFiles().toList();
    final List<String> stale = <String>[];
    for (final _ForbiddenPattern pattern in _forbiddenPathForms) {
      for (final String suffix in pattern.allowed.keys) {
        final Iterable<File> hits = files.where(
          (File f) => _normalize(f.path).endsWith(suffix),
        );
        if (hits.isEmpty) {
          stale.add('[${pattern.name}] $suffix（文件不在扫描面）');
        } else if (!hits.any(
          (File f) => pattern.regex.hasMatch(f.readAsStringSync()),
        )) {
          stale.add('[${pattern.name}] $suffix（已无命中）');
        }
      }
    }
    expect(
      stale,
      isEmpty,
      reason: 'W6 白名单条目已无真实命中，请删除对应豁免：\n${stale.join('\n')}',
    );
  });

  test('W6 豁免自证：UPSTREAM.md 仍记载旧目录形态（否则把它移回扫描面）', () {
    final String upstream = File(
      '../native/fushidicts/UPSTREAM.md',
    ).readAsStringSync();
    expect(
      _forbiddenPathForms.any(
        (_ForbiddenPattern p) => p.regex.hasMatch(upstream),
      ),
      isTrue,
      reason:
          'UPSTREAM.md 已无任何旧目录/标识命中——它的扫描面豁免过期了，'
          '请删掉 _pathFormExcluded 里的对应排除，防止豁免退化成盲区。',
    );
  });
}
