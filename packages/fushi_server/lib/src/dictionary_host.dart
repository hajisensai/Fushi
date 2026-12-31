/// 无头服务端的词典引擎：把 C++ fushidicts（与 app 同一份原生库、同一份 Dart 封装
/// [FushiDicts]）装进服务端，给互联对端提供查词（`/api/lookup/dictionary`）、
/// 词典媒体（`/api/media/dictionary`）与查词历史。
///
/// 词典本身经互联推送进来（`/api/library/dictionaries`，[LocalLibraryHostService]
/// 落 DB 元数据 + 资源目录），这里只负责「DB 里有哪些词典 → 引擎装哪些」与查询。
/// 与 app 的 `AppModel._rebuildDictPathsCache` / `lookup` /
/// `_AppModelRemoteLookupService` 一一对应；差别只在数据来源（服务端没有
/// DictionaryRepository 的内存缓存，直接读 DB）与没有 UI 侧的远端回落。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_anki/fushi_anki_core.dart'
    show
        ankiDictionaryMediaCacheDirPath,
        ankiDictionaryMediaCacheFilename,
        writeAnkiMediaStagingFile;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart';
import 'package:fushi_engine/dictionary/dictionary_browse_ops.dart'
    show DictionaryBrowseTarget;
import 'package:fushi_engine/dictionary/dictionary_engine_hooks.dart';
import 'package:fushi_engine/dictionary/dictionary_install.dart';
import 'package:fushi_engine/dictionary/dictionary_startup_backfill.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteDictionaryInfo;
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_server/src/word_audio_host.dart';

/// 显式确认 fushidicts 原生库可用（引擎 isolate 加载原生库、绑定全部符号），加载不了抛唯一加载器的
/// [NativeLibraryUnavailableError]（点名库、逐个候选的原因与修法；引擎 isolate 里抛的原对象经共享
/// 回信信封原样带回）。[libraryPath] 为 null 走加载器的默认候选（`FUSHI_DICTS_LIB`、可执行文件旁、
/// bundle 的 `lib/`、裸名）。服务端启动（[ServerDictionaryHost.start]）与 `dict add` 共用这一处：
/// 缺库在用引擎之前暴露，失败一路抛到各自的总出口（启动失败 / CLI 退出码 69），没有「起来了但
/// 查不了词」的状态。
Future<void> ensureServerDictionaryEngine({String? libraryPath}) {
  FushiDicts.nativeLibraryPath = libraryPath;
  return FushiDicts.ensureNativeLibrary();
}

/// 变形表目录（含 `manifest.json` + `<lang>.json`）的环境变量覆盖。
const String kFushiTransformsDirEnv = 'FUSHI_TRANSFORMS_DIR';

/// app 的 `DictionaryMediaType.uniqueKey`（查词搜索历史的 historyKey，冻结）。
const String kDictionarySearchHistoryKey = 'dictionary_media_type';

/// 服务端的词典宿主：把 DB 里的词典装进引擎，查词走与 app 相同的本机查词管线
/// （`prepareLookupText` → `runLocalLookup`，后台 isolate），HTTP isolate 不跑引擎。
class ServerDictionaryHost {
  ServerDictionaryHost({
    required this.db,
    required this.dictionaryResourceRoot,
    this.indexCacheDirectory,
    String? libraryPath,
    Directory? transformsDir,
  }) : _libraryPath = libraryPath,
       _transformsDir = transformsDir ?? resolveTransformsDirectory();

  final FushiDatabase db;
  final Directory dictionaryResourceRoot;

  /// 引擎派生索引（联合过滤器）的缓存目录；null = 不落盘、每次装载后在内存里现建。
  final Directory? indexCacheDirectory;
  final String? _libraryPath;
  final Directory? _transformsDir;

  /// 服务端自己的词典选择（一次 DB 读的快照）。引擎装的是**全部**词典，这里的顺序与
  /// 关掉的名单只充当「请求没带词典选择」（浏览器扩展 / 旧客户端）时的默认选择；请求
  /// 带了选择时经 [DictionarySelection.forRequester] 套上去（[selectionFor]）。
  DictionarySelection _selection = DictionarySelection.nothingHidden;
  int _loadedCount = 0;
  bool _transformsLoaded = false;

  /// 当前装进引擎的词典数（四桶合计，不去重）。
  int get loadedCount => _loadedCount;

  /// 点名的原生库路径（null = 加载器的默认候选：`FUSHI_DICTS_LIB`、可执行文件旁、bundle 的 `lib/`、裸名）。
  String? get libraryPath => _libraryPath;

  /// 去屈折变形表目录（null = 没找到，查词只匹配原形）。
  String? get transformsPath => _transformsDir?.path;

  /// 变形表是否已预载进引擎（给 WebUI 状态行：没装时「食べた」查不到「食べる」）。
  bool get transformsLoaded => _transformsLoaded;

  /// 加载原生库、预载变形表、按 DB 装载词典。原生库加载不了抛 [NativeLibraryUnavailableError]
  /// （点名库、逐个候选的原因与修法）：服务端启动失败，不带着查不了词的引擎起服务。
  Future<void> start() async {
    FushiDicts.unionFilterCacheDirectory = indexCacheDirectory?.path;
    // 显式的原生库就绪命令：dlopen / 符号缺失在这里暴露，而不是在第一次查词时。词典由
    // 下面的 refresh 排期装载。
    await ensureServerDictionaryEngine(libraryPath: _libraryPath);
    await _preloadTransforms();
    await _recoverInstall();
    await upgradeDictionaryFormats();
    await refresh();
    _backfills = _runStartupBackfills();
  }

  Future<void> _backfills = Future<void>.value();

  /// [start] 在后台排的存量词典补写（[runDictionaryStartupBackfills]）跑完的时刻。停服务时
  /// 释放引擎之前先等它（补写在维护 isolate 里读写词典目录）；测试据此等补写落盘。
  Future<void> get backfillsDone => _backfills;

  /// 存量词典的启动期补写：与 app 的词典维护服务同一处（engine 的
  /// [runDictionaryStartupBackfills]：redirect 标记 → styles.css「已内联样式表」标记 → 翻阅键表，
  /// 键表跟随 [kDictBrowseFeatureEnabled]）。不挡启动：引擎已按 DB 装好、查词照常；补上的标记
  /// 下一次装载词典时生效。只补释义词典；失败只记日志。
  Future<void> _runStartupBackfills() async {
    try {
      final List<DictionaryMetaRow> rows = await db.getAllDictionaryMetadata();
      await runDictionaryStartupBackfills(
        <String>[
          for (final DictionaryMetaRow r in rows)
            if (dictionaryTypeFromName(r.type) == DictionaryType.term)
              p.join(dictionaryResourceRoot.path, r.name),
        ],
        onStep: (DictionaryBackfillOutcome outcome) {
          final String source = 'ServerDictionaryHost.${outcome.step.name}';
          if (outcome.error case final Object error) {
            engineLog.log(source, error, outcome.stack);
          } else if (outcome.failureMessage case final String message) {
            engineLog.logDiagnostic(source, message);
          }
        },
      );
    } catch (e, st) {
      engineLog.log('ServerDictionaryHost.startupBackfills', e, st);
    }
  }

  /// 翻阅操作（`server.dictionary.headwords.search` / `.article.get`）眼里的词典清单：DB 里的
  /// **全部**词典，按「类型 → 顺序」排（与 app 词典管理页同序）；默认检索没被设成「默认关」
  /// 的释义词典（[isServerDictionaryHiddenByDefault]，与查词时没带选择的请求同一份判据）。
  Future<List<DictionaryBrowseTarget>> browseTargets() async {
    final List<DictionaryMetaRow> rows = await db.getAllDictionaryMetadata();
    final List<(DictionaryType, DictionaryMetaRow)> typed =
        <(DictionaryType, DictionaryMetaRow)>[
          for (final DictionaryMetaRow r in rows)
            (dictionaryTypeFromName(r.type), r),
        ]..sort((
          (DictionaryType, DictionaryMetaRow) a,
          (DictionaryType, DictionaryMetaRow) b,
        ) {
          final int byType = a.$1.index.compareTo(b.$1.index);
          return byType != 0 ? byType : a.$2.order.compareTo(b.$2.order);
        });
    return <DictionaryBrowseTarget>[
      for (final (DictionaryType type, DictionaryMetaRow r) in typed)
        DictionaryBrowseTarget(
          name: r.name,
          displayName: dictionaryDisplayName(r.name, r.displayName),
          searchedByDefault:
              type == DictionaryType.term &&
              !isServerDictionaryHiddenByDefault(r),
        ),
    ];
  }

  /// 上一个进程装词典装到一半退出时，按安装日志恢复旧本或清掉旧本；此刻引擎还没装载。
  /// 恢复不了只记日志：现有词典照常可用，日志留着，下次启动再试。
  Future<void> _recoverInstall() async {
    try {
      final Map<String, DictionaryMetaRow> rows = <String, DictionaryMetaRow>{
        for (final DictionaryMetaRow r in await db.getAllDictionaryMetadata())
          r.name: r,
      };
      await DictionaryInstall.recover(dictionaryResourceRoot, (String name) {
        final DictionaryMetaRow? row = rows[name];
        return row == null ? null : DictionaryInstall.stampOf(row.metadataJson);
      }, flushCommits: db.flushCommitsToDisk);
      await DictionaryInstall.purgeStages(dictionaryResourceRoot);
    } on Exception catch (e, st) {
      engineLog.log('ServerDictionaryHost.recoverInstall', e, st);
    }
  }

  /// 把 DB 里全部词典目录原地升级到当前磁盘格式（[FushiDicts.upgradeDictionaryFormats]），
  /// 在 [start] 里首次 [refresh] 之前跑：此刻引擎是空的、没有映射，升级完旧文件当场
  /// 就清得掉（Windows 上也是），首次装载直接用上新格式，不必像 app 那样重载 + 补跑。
  ///
  /// 服务端没有 UI：打开始 / 逐本「已升级」/ 汇总诊断日志。失败（-1）/ 不适用（2）
  /// 的词典按旧格式照常可用，下次启动再试；任何异常（原生库缺导出等）只记日志，
  /// 不阻止启动。与删 / 覆盖词典（管理接口经 [withDictionaryMappingsReleased]）的
  /// 串行由 [FushiDicts.upgradeDictionaryFormats] 的借用账本保证。
  Future<void> upgradeDictionaryFormats() async {
    try {
      final List<DictionaryMetaRow> rows = await db.getAllDictionaryMetadata();
      final List<String> dirs = <String>[
        for (final DictionaryMetaRow r in rows)
          p.join(dictionaryResourceRoot.path, r.name),
      ];
      if (dirs.isEmpty) return;
      engineLog.logDiagnostic(
        'ServerDictionaryHost',
        'checking dictionary format of ${dirs.length} dictionaries',
      );
      final FushiDictUpgradeReport report =
          await FushiDicts.upgradeDictionaryFormats(
            dirs,
            onProgress:
                (
                  int done,
                  int total,
                  String dir,
                  FushiDictUpgradeOutcome outcome,
                ) {
                  if (outcome != FushiDictUpgradeOutcome.upgraded) return;
                  engineLog.logDiagnostic(
                    'ServerDictionaryHost',
                    'upgraded dictionary format ($done/$total): '
                        '${p.basename(dir)}',
                  );
                },
          );
      String names(List<String> list) => list.map(p.basename).join(', ');
      engineLog.logDiagnostic(
        'ServerDictionaryHost',
        'dictionary format: ${report.upgraded.length} upgraded, '
            '${report.upToDate.length} up to date, ${report.notApplicable.length} kept legacy'
            '${report.notApplicable.isEmpty ? '' : ' (${names(report.notApplicable)})'}, '
            '${report.failed.length} failed'
            '${report.failed.isEmpty ? '' : ' (${names(report.failed)})'}',
      );
    } catch (e, st) {
      engineLog.log('ServerDictionaryHost.upgradeDictionaryFormats', e, st);
    }
  }

  Future<void> _preloadTransforms() async {
    final Directory? dir = _transformsDir;
    if (dir == null) {
      engineLog.logDiagnostic(
        'ServerDictionaryHost',
        tr(
          '没找到变形表目录（设 $kFushiTransformsDirEnv 或随包放 share/fushi/transforms），'
              '查词不做去屈折',
          'Transforms directory not found (set $kFushiTransformsDirEnv or ship share/fushi/transforms); '
              'lookups will not deinflect',
        ),
      );
      return;
    }
    await FushiDicts.preloadTransformsFrom((String assetKey) {
      // 资源键形如 `assets/transforms/<file>`，只取文件名，落到目录内。
      return File(p.join(dir.path, p.basename(assetKey))).readAsString();
    });
    _transformsLoaded = true;
  }

  /// 按 DB 当前的词典元数据重载引擎（导入 / 删除词典后由库服务回调）。
  ///
  /// **全部**词典都装进引擎（`hidden: false`）：每个请求可以带自己的词典选择
  /// （见 [DictionarySelection.forRequester]），服务端的开关只是没带选择时的默认，
  /// 排除在引擎里截断前做（`excludedDictionaries`），不靠「不装载」。混合词典汉字
  /// 部分的 kanjiHidden 仍按 metadata 在装载时生效（请求方的名单只按名字，表达不了
  /// 「这本的汉字部分」）。
  ///
  /// 装载集合是派生值（[EngineLoadSpec]，含磁盘内容版本）：与引擎当前那份相等就不
  /// 重装；要重装时整套装载在后台 isolate 里做（[FushiDicts.loadPendingAsync]），
  /// HTTP isolate 不停下来等词典的整读与 mmap 触页。
  Future<void> refresh() async {
    final List<DictionaryMetaRow> rows = await db.getAllDictionaryMetadata()
      ..sort(
        (DictionaryMetaRow a, DictionaryMetaRow b) =>
            a.order.compareTo(b.order),
      );
    // 分桶规则与 app 同一份（fushi_dictionary 的 bucketDictPaths / dictPathEntryOf）：
    // 混合词典的术语部分按 hiddenLanguages、汉字部分按 kanjiHidden 各自判定，汉字桶按
    // 「汉字」分区顺序（kanjiOrder）装载（BUG-3573）。
    final List<DictPathEntry> entries = <DictPathEntry>[];
    final List<String> termOrder = <String>[];
    final Set<String> hidden = <String>{};
    final Set<String> kanjiDictionaries = <String>{};
    final List<bool> exists = await Future.wait(<Future<bool>>[
      for (final DictionaryMetaRow r in rows)
        Directory(p.join(dictionaryResourceRoot.path, r.name)).exists(),
    ]);
    for (int i = 0; i < rows.length; i++) {
      final DictionaryMetaRow r = rows[i];
      final String dir = p.join(dictionaryResourceRoot.path, r.name);
      if (isServerDictionaryHiddenByDefault(r)) hidden.add(r.name);
      final DictionaryType type = dictionaryTypeFromName(r.type);
      if (type == DictionaryType.term) termOrder.add(r.name);
      if (type == DictionaryType.kanji) kanjiDictionaries.add(r.name);
      entries.add(
        dictPathEntryOf(
          type: type,
          path: dir,
          exists: exists[i],
          hidden: false,
          metadata: _decodeStringMap(r.metadataJson),
          order: r.order,
          languageOverride: r.languageOverride,
        ),
      );
    }
    final b = bucketDictPaths(entries);
    final List<String> loaded = <String>{
      ...b.term,
      ...b.freq,
      ...b.pitch,
      ...b.kanji,
    }.toList();
    final List<String> stamps = await Future.wait(<Future<String>>[
      for (final String dir in loaded) engineContentStampOf(dir),
    ]);
    unawaited(
      FushiDicts.schedule(
        EngineLoadSpec(
          termPaths: b.term,
          freqPaths: b.freq,
          pitchPaths: b.pitch,
          kanjiPaths: b.kanji,
          termLanguages: termDictLanguagesOf(entries),
          contentStamps: <String, String>{
            for (int i = 0; i < loaded.length; i++) loaded[i]: stamps[i],
          },
        ),
      ),
    );
    await FushiDicts.loadPendingAsync();
    _selection = DictionarySelection(
      hiddenDictionaryNames: Set<String>.unmodifiable(hidden),
      termDictionaryOrder: List<String>.unmodifiable(termOrder),
      kanjiDictionaryNames: Set<String>.unmodifiable(kanjiDictionaries),
      // 引擎装了全部词典（含关掉的纯汉字词典），默认选择也要按名剔它们的汉字结果；
      // 混合词典的汉字部分由自己的 kanjiHidden 在装载时生效（BUG-3573）。
      hiddenKanjiDictionaryNames: Set<String>.unmodifiable(
        hidden.intersection(kanjiDictionaries),
      ),
    );
    _loadedCount =
        b.term.length + b.freq.length + b.pitch.length + b.kanji.length;
    engineLog.logDiagnostic(
      'ServerDictionaryHost',
      'loaded ${b.term.length} term / ${b.freq.length} freq / '
          '${b.pitch.length} pitch / ${b.kanji.length} kanji dictionaries',
    );
  }

  /// 服务端自己的「默认关掉」判据：与清单下发的 `defaultEnabled` 同一份
  /// （[RemoteDictionaryInfo.isDictionaryHiddenByDefault]）。
  static bool isServerDictionaryHiddenByDefault(DictionaryMetaRow row) =>
      RemoteDictionaryInfo.isDictionaryHiddenByDefault(row);

  /// 这次查词生效的词典选择：[config] 为 null（请求没带 `dictionaries`）用服务端自己
  /// 的顺序与关掉的名单；否则它是本次请求的唯一真相（[DictionarySelection.forRequester]）。
  DictionarySelection selectionFor(RemoteLookupDictionaryConfig? config) =>
      config == null
      ? _selection
      : _selection.forRequester(excluded: config.excluded, order: config.order);

  static Map<String, String> _decodeStringMap(String raw) {
    try {
      final Object? v = jsonDecode(raw);
      return v is Map
          ? <String, String>{
              for (final MapEntry<Object?, Object?> e in v.entries)
                '${e.key}': '${e.value}',
            }
          : const <String, String>{};
    } on FormatException {
      return const <String, String>{};
    }
  }

  /// 查一个词：与 app 同一条本机查词管线——清洗 + 振假名对齐（`prepareLookupText`）→
  /// 词典引擎 isolate（`runLocalLookup`：引擎 lookup、排除词典的频率 / 音调剔除、单汉字
  /// 附汉字桶、结果文档与投影）。HTTP isolate 只发请求、收成品，引擎不在它上面跑。
  ///
  /// [chineseSimpToTrad]：这次要简繁互查时置 true，判据见
  /// [serverLookupUsesChineseScriptVariants]。[rubySpans] 以 [rawTerm] 为坐标系。
  /// [config]：请求方配置的词典选择（[selectionFor]）。[popupOnly]：只要弹窗投影
  /// （浏览器扩展），不物化词条。
  ///
  /// 引擎未就绪、查询串清洗后为空、后台关停时返回 null（都按「无结果」回给请求方）。
  Future<FushiLookupOutcome?> lookup(
    String rawTerm, {
    required int maximumTerms,
    bool chineseSimpToTrad = false,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
    RemoteLookupDictionaryConfig? config,
    bool popupOnly = false,
  }) async {
    final PreparedLookupText text = prepareLookupText(
      rawTerm,
      rubySpans: rubySpans,
    );
    if (text.isBlank) return null;
    final FushiLookupOutcome? outcome = await runLocalLookup(
      text: text,
      maxTerms: maximumTerms,
      selection: selectionFor(config),
      chineseSimpToTrad: chineseSimpToTrad,
      popupOnly: popupOnly,
    );
    return outcome == null || outcome.superseded ? null : outcome;
  }

  /// 词典名 → 词典自带 CSS，给 `/api/lookup/dictionary/styles`（对端弹窗渲染本机结果）。
  Map<String, String> styles() => FushiDicts.dictionaryStyles;

  /// 词典媒体字节（外字 / 音调图），给 `/api/media/dictionary` 与制卡落缓存。
  ///
  /// 一条词典引擎命令：字节在引擎 isolate 里读出来再传回，HTTP isolate 上不做词典
  /// FFI（大媒体文件的读取不再卡住其它请求）。
  Future<Uint8List?> mediaFile(String dictionary, String path) =>
      FushiDicts.mediaFile(dictionary, path);

  /// 制卡前把载荷里登记的词典媒体（`[{dictionary, path}]` JSON 串）落进 Anki 媒体
  /// 缓存，制卡渲染从那里读字节（与 app 的 `writeDictionaryMediaCache` 同一约定）。
  /// 取不到的条目只留痕跳过（该条退回 alt 文本），不阻断制卡。
  Future<void> writeDictionaryMediaCache(String dictionaryMediaJson) async {
    if (dictionaryMediaJson.isEmpty || dictionaryMediaJson == '[]') return;
    final Object? decoded;
    try {
      decoded = jsonDecode(dictionaryMediaJson);
    } on FormatException catch (e) {
      engineLog.logDiagnostic(
        'ServerDictionaryHost.media',
        tr('payload JSON 解析失败: $e', 'Failed to parse payload JSON: $e'),
      );
      return;
    }
    if (decoded is! List || decoded.isEmpty) return;
    final Directory dir = Directory(ankiDictionaryMediaCacheDirPath());
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final List<({String dictionary, String path})> wanted =
        <({String dictionary, String path})>[];
    final List<String> names = <String>[];
    for (final Object? raw in decoded) {
      if (raw is! Map) continue;
      final String dict = raw['dictionary']?.toString() ?? '';
      final String path = raw['path']?.toString() ?? '';
      if (dict.isEmpty || path.isEmpty) continue;
      final String name = ankiDictionaryMediaCacheFilename(dict, path);
      if (File(p.join(dir.path, name)).existsSync()) continue;
      wanted.add((dictionary: dict, path: path));
      names.add(name);
    }
    // 一条引擎命令取整批字节。
    final List<Uint8List?> loaded = await FushiDicts.mediaFiles(wanted);
    for (int i = 0; i < wanted.length; i++) {
      final String dict = wanted[i].dictionary;
      final String path = wanted[i].path;
      final Uint8List? bytes = loaded[i];
      if (bytes == null || bytes.isEmpty) {
        engineLog.logDiagnostic(
          'ServerDictionaryHost.media',
          tr(
            '词典「$dict」取不到媒体字节: $path',
            'Cannot read media bytes from dictionary "$dict": $path',
          ),
        );
        continue;
      }
      await writeAnkiMediaStagingFile(names[i], bytes: bytes, dir: dir);
    }
  }
}

/// 「这次服务端查词要不要简繁互查」的唯一判据（纯函数，便于单测）：开关取请求方发来的
/// [requested]（没发 = 浏览器扩展 / 旧客户端，取服务端开关 [serverToggle]，默认关），
/// 开着且请求方声明的 [language] 是中文才开。服务端没有「当前查词语言」，语言未知一律不开。
bool serverLookupUsesChineseScriptVariants({
  required bool? requested,
  required String? language,
  required bool serverToggle,
}) =>
    (requested ?? serverToggle) &&
    language != null &&
    isChineseLanguageTag(language);

/// 互联查词 service：查词走 [ServerDictionaryHost]，单词音频走 [ServerWordAudio]
/// （本地音频库 + 在线来源；没给 = 没有发音，`/api/lookup/audio` 回「未命中」）。
///
/// 简繁互查按 [serverLookupUsesChineseScriptVariants] 判；[scriptVariantsEnabled] 读服务端
/// 配置 `lookup_chinese_script_variants`（`ServerConfig.lookupChineseScriptVariants`，默认关，
/// WebUI「设置」页可改），不给 = 恒关。
class ServerRemoteLookupService
    implements
        FushiRemoteLookupService,
        FushiRemoteLemmaService,
        FushiRemoteAudioListService,
        FushiRemoteAudioAvailability {
  ServerRemoteLookupService(
    this.dictionaries, {
    this.wordAudio,
    bool Function()? scriptVariantsEnabled,
  }) : _scriptVariantsEnabled = scriptVariantsEnabled ?? _alwaysOff;

  static bool _alwaysOff() => false;

  final ServerDictionaryHost dictionaries;
  final ServerWordAudio? wordAudio;
  final bool Function() _scriptVariantsEnabled;

  @override
  Future<LookupOutcome> lookup(LookupQuery query) async {
    final FushiLookupOutcome? outcome = await dictionaries.lookup(
      query.rawTerm,
      maximumTerms: query.maxTerms,
      chineseSimpToTrad: serverLookupUsesChineseScriptVariants(
        requested: query.chineseScriptVariants,
        language: query.language,
        serverToggle: _scriptVariantsEnabled(),
      ),
      rubySpans: query.rubySpans,
      config: query.dictionaryConfig,
      popupOnly: query.popupOnly,
    );
    final LookupDocument? popup = outcome?.popupDocument;
    return LookupOutcome(
      result: outcome?.result,
      popup: popup == null || popup.headwords.isEmpty
          ? null
          : RemoteDictionaryPopupLookup(
              popupJson: popup.toPopupJson(),
              bestLength: popup.bestLength,
            ),
      dictionaryConfigApplied: query.dictionaryConfig != null,
    );
  }

  @override
  Future<RemoteAudioLookup?> lookupAudio(WordAudioRequest request) async =>
      wordAudio?.lookup(request);

  @override
  Future<List<RemoteAudioChoice>> listAudio(WordAudioRequest request) async =>
      await wordAudio?.list(request) ?? const <RemoteAudioChoice>[];

  @override
  List<String> get wordAudioEntries =>
      wordAudio?.enabledEntries ?? const <String>[];

  /// 浏览器扩展弹窗的变形匹配（`/api/lookup/lemmas`）：与 app 当 host 同一份本机引擎实现。
  @override
  Future<List<List<LemmaToken>>?> lemmaTokens(List<String> texts) =>
      lemmaTokensFor(texts);
}

/// 查词历史（浏览器扩展 / 对端 `record: true`）落服务端 DB：与 app 同两张表——
/// `dictionary_history`（完整结果，按词去重、保留最近 [maximumResults] 条）与
/// `search_history_items`（historyKey = [kDictionarySearchHistoryKey]，保留最近
/// [maximumSearchTerms] 条）。写入串行，[idle] 等全部落库。
class ServerRemoteHistoryService implements FushiRemoteHistoryService {
  ServerRemoteHistoryService(
    this.db, {
    this.maximumResults = 10,
    this.maximumSearchTerms = 60,
  });

  final FushiDatabase db;
  final int maximumResults;
  final int maximumSearchTerms;
  Future<void> _tail = Future<void>.value();

  /// 已排队的历史写入全部落库后完成。
  Future<void> get idle => _tail;

  @override
  void recordHistory(DictionarySearchResult result) {
    if (result.searchTerm.trim().isEmpty) return;
    _tail = _tail.then((_) => _write(result)).catchError((
      Object e,
      StackTrace st,
    ) {
      engineLog.log('ServerRemoteHistoryService.recordHistory', e, st);
    });
  }

  Future<void> _write(DictionarySearchResult result) async {
    final String term = result.searchTerm;
    await db.upsertSearchHistoryItem(
      SearchHistoryItemsCompanion.insert(
        historyKey: kDictionarySearchHistoryKey,
        searchTerm: term,
        uniqueKey: '$kDictionarySearchHistoryKey/$term',
      ),
    );
    await db.trimSearchHistory(kDictionarySearchHistoryKey, maximumSearchTerms);
    if (result.entries.isEmpty) return;
    final List<String> kept = <String>[];
    for (final DictionaryHistoryRow row in await db.getAllDictionaryHistory()) {
      final String? rowTerm = _searchTermOf(row.resultJson);
      if (rowTerm == term) continue;
      kept.add(row.resultJson);
    }
    kept.add(result.toJson());
    final List<String> tail = kept.length > maximumResults
        ? kept.sublist(kept.length - maximumResults)
        : kept;
    await db.replaceAllDictionaryHistory(<DictionaryHistoryCompanion>[
      for (int i = 0; i < tail.length; i++)
        DictionaryHistoryCompanion.insert(position: i, resultJson: tail[i]),
    ]);
  }

  static String? _searchTermOf(String resultJson) {
    try {
      final Object? v = jsonDecode(resultJson);
      return v is Map ? v['searchTerm']?.toString() : null;
    } on FormatException {
      return null;
    }
  }
}

/// 变形表目录：`FUSHI_TRANSFORMS_DIR` > bundle 里的 `share/fushi/transforms` >
/// 源码树里的 `fushi/assets/transforms`（`dart run` 开发态）。都没有返回 null。
Directory? resolveTransformsDirectory({
  Map<String, String>? environment,
  String? executablePath,
  Uri? scriptUri,
}) {
  final String? env =
      (environment ?? Platform.environment)[kFushiTransformsDirEnv];
  final String exeDir = p.dirname(
    executablePath ?? Platform.resolvedExecutable,
  );
  final List<String> candidates = <String>[
    if (env != null && env.trim().isNotEmpty) env.trim(),
    p.normalize(p.join(exeDir, '..', 'share', 'fushi', 'transforms')),
    p.join(exeDir, 'transforms'),
  ];
  final Uri script = scriptUri ?? Platform.script;
  if (script.isScheme('file')) {
    // packages/fushi_server/bin/<script>.dart → 仓库根/fushi/assets/transforms
    candidates.add(
      p.normalize(
        p.join(
          p.dirname(script.toFilePath()),
          '..',
          '..',
          '..',
          'fushi',
          'assets',
          'transforms',
        ),
      ),
    );
  }
  for (final String c in candidates) {
    if (File(p.join(c, 'manifest.json')).existsSync()) return Directory(c);
  }
  return null;
}
