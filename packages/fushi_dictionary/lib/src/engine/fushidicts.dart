import 'dart:async';
import 'dart:collection';
import 'dart:convert' show jsonDecode, utf8;
import 'dart:ffi';
import 'dart:io' show Directory, File, Platform, RandomAccessFile;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_core/fushi_core.dart'
    show fushiDebugPrint, spawnOwnedIsolate, runIsolateWithRoots;
import 'package:fushi_ffi_view/fushi_ffi_view.dart';
import 'package:fushi_isolate_reply/fushi_isolate_reply.dart';
import 'package:meta/meta.dart';

import '../ffi/fushidicts_ffi_bindings.dart';
import '../language/transform_description_i18n.dart';
import '../lookup/lookup_document.dart';
import '../lookup/lookup_text.dart' show lookupDisplayTerm;
import '../models/dictionary_search_result.dart';
import 'background_borrow.dart';
import 'dictionary_buckets.dart'
    show DictionaryType, decodeDictTypeFromBlobHeader;
import 'engine_load_spec.dart';
import 'headword_models.dart';
import 'lookup_scheduler.dart';
import 'ruby_spans.dart';
// 变形表资源的读法按宿主分：Flutter app 走 rootBundle（`dart.library.ui` 分支），
// 纯 Dart 宿主（无头服务端）落到 stub，改用 [FushiDicts.preloadTransformsFrom]
// 自己读文件。本文件因此零 Flutter，可进 fushi_dictionary_core 子 barrel。
import 'transform_asset_loader_stub.dart'
    if (dart.library.ui) 'transform_asset_loader_flutter.dart';
import 'fushidicts_models.dart';

export '../ffi/fushidicts_ffi_bindings.dart'
    show NativeLibraryUnavailableError, kFushiDictsLibEnv, kFushiDictsSpec;
export 'fushidicts_models.dart';
export 'background_borrow.dart' show BackgroundBorrowLedger;
export 'engine_load_spec.dart';
export 'headword_models.dart';
export 'lookup_scheduler.dart' show LookupJobScheduler;
export 'ruby_spans.dart';

part 'background_lookup.dart';
part 'engine_isolate.dart';
part 'headword_engine.dart';

// ── conversion helpers ──────────────────────────────────────────────

/// Converts a possibly-null native UTF-8 pointer to a Dart string, treating
/// nullptr as '' so a native OOM/error path that left a string field NULL
/// cannot crash the Dart side with a null dereference (HBK-AUDIT-032/097).
String _utf8OrEmpty(Pointer<Utf8> p) {
  if (p == nullptr) return '';
  try {
    return p.toDartString();
  } on FormatException {
    // 词典数据含非法 UTF-8 字节（非标准编码导入的词典）：容错解码替换非法字节，
    // 而非让 FormatException 崩掉整个词典初始化 / 查词（getStyles 等触点）。
    // toDartString 内部是严格 utf8.decode，不支持容错；故手动读到首个 NUL 的
    // 字节后用 allowMalformed 解码。
    final Pointer<Uint8> bytes = p.cast<Uint8>();
    int len = 0;
    while (bytes[len] != 0) {
      len++;
    }
    return utf8.decode(bytes.asTypedListOutOfLine(len), allowMalformed: true);
  }
}

FushiTermResult _convertTerm(FfiTermResult ffi) {
  final glossaries = <FushiGlossaryEntry>[];
  if (ffi.glossaryCount > 0 && ffi.glossaries != nullptr) {
    for (int i = 0; i < ffi.glossaryCount; i++) {
      final g = ffi.glossaries[i];
      glossaries.add(
        FushiGlossaryEntry(
          dictName: _utf8OrEmpty(g.dictName),
          glossary: _utf8OrEmpty(g.glossary),
          definitionTags: _utf8OrEmpty(g.definitionTags),
          termTags: _utf8OrEmpty(g.termTags),
        ),
      );
    }
  }

  final frequencies = <FushiFrequencyEntry>[];
  if (ffi.frequencyCount > 0 && ffi.frequencies != nullptr) {
    for (int i = 0; i < ffi.frequencyCount; i++) {
      final f = ffi.frequencies[i];
      final freqs = <FushiFrequency>[];
      for (int j = 0; j < f.count; j++) {
        freqs.add(
          FushiFrequency(
            value: f.values[j],
            displayValue: _utf8OrEmpty(f.displayValues[j]),
          ),
        );
      }
      frequencies.add(
        FushiFrequencyEntry(
          dictName: _utf8OrEmpty(f.dictName),
          frequencies: freqs,
        ),
      );
    }
  }

  final pitches = <FushiPitchEntry>[];
  if (ffi.pitchCount > 0 && ffi.pitches != nullptr) {
    for (int i = 0; i < ffi.pitchCount; i++) {
      final p = ffi.pitches[i];
      final positions = <int>[];
      for (int j = 0; j < p.count; j++) {
        positions.add(p.positions[j]);
      }
      final transcriptions = <String>[];
      if (p.transcriptionCount > 0 && p.transcriptions != nullptr) {
        for (int j = 0; j < p.transcriptionCount; j++) {
          transcriptions.add(_utf8OrEmpty(p.transcriptions[j]));
        }
      }
      final patterns = <String>[];
      if (p.patternCount > 0 && p.patterns != nullptr) {
        for (int j = 0; j < p.patternCount; j++) {
          patterns.add(_utf8OrEmpty(p.patterns[j]));
        }
      }
      pitches.add(
        FushiPitchEntry(
          dictName: _utf8OrEmpty(p.dictName),
          pitchPositions: positions,
          patterns: patterns,
          transcriptions: transcriptions,
        ),
      );
    }
  }

  return FushiTermResult(
    expression: _utf8OrEmpty(ffi.expression),
    reading: _utf8OrEmpty(ffi.reading),
    rules: _utf8OrEmpty(ffi.rules),
    glossaries: glossaries,
    frequencies: frequencies,
    pitches: pitches,
  );
}

FushiKanjiResult _convertKanji(FfiKanjiResult ffi) {
  final meanings = <String>[];
  if (ffi.meaningCount > 0 && ffi.meanings != nullptr) {
    for (int i = 0; i < ffi.meaningCount; i++) {
      meanings.add(_utf8OrEmpty(ffi.meanings[i]));
    }
  }
  final stats = <String, String>{};
  if (ffi.statCount > 0 &&
      ffi.statKeys != nullptr &&
      ffi.statValues != nullptr) {
    for (int i = 0; i < ffi.statCount; i++) {
      final String key = _utf8OrEmpty(ffi.statKeys[i]);
      if (key.isEmpty) continue;
      stats[key] = _utf8OrEmpty(ffi.statValues[i]);
    }
  }
  return FushiKanjiResult(
    character: _utf8OrEmpty(ffi.character),
    onyomi: _utf8OrEmpty(ffi.onyomi),
    kunyomi: _utf8OrEmpty(ffi.kunyomi),
    radical: _utf8OrEmpty(ffi.radical),
    strokes: ffi.strokes,
    meanings: meanings,
    stats: stats,
    dictName: _utf8OrEmpty(ffi.dictName),
  );
}

/// 词典引擎所在的常驻后台 isolate 的 debugName（见 `engine_isolate.dart`）。
const String kDictEngineIsolateName = 'fushi-dict-engine';

/// 最近一条引擎回信 / 快照来自哪个 isolate（debugName）；只给测试观测用。
@visibleForTesting
String? debugLastEngineIsolate;

/// 借引擎句柄跑后台作业（[FushiDicts.runWithCorpusTerms]）的 isolate debugName。
const String kCorpusIngestIsolateName = 'fushi-corpus-ingest';

/// 与 fushidicts_ffi.cpp 的 `kLookupFlagChineseSimpToTrad` 同值。
const int _lookupFlagChineseSimpToTrad = 1;

/// 一段文本的分词结果：每段的 UTF-16 码元数（总和 = 原文长度）与每段读音
/// （没要读音时为空表）。
typedef FushiTokenizedText = ({List<int> lengths, List<String> readings});

/// 一批句子的语料词元函数（原生线格式的原样字节，见 [FushiDictsEngine.corpusTerms]）。
typedef FushiCorpusTermsFn = Uint8List Function(List<String> sentences);

/// 一批文本的「每个词元全部候选原形」函数（原生线格式的原样字节，见
/// [FushiDictsEngine.lemmaCandidatesAt]）。
typedef FushiLemmaCandidatesFn = Uint8List Function(List<String> texts);

/// 借出的句柄给后台作业的是哪一个批量词元函数。
enum _BorrowedTerms { corpusTerms, lemmaCandidates }

// ── 宿主一侧：引擎的门面 ─────────────────────────────────────────────

/// 词典引擎的宿主门面：**全部是命令**，原生句柄不在调用方的 isolate 里。
///
/// 句柄由常驻后台 isolate（[kDictEngineIsolateName]）独占：装载、查词、分词、匹配
/// 长度、词频、媒体、样式都在那里跑，宿主只发命令、收成品。引擎的状态（装了哪些
/// 词典、有没有待装的、映射是否被要求保持释放）只存在那一处；宿主拿到的是它推过来
/// 的快照（[snapshot] / [snapshots]），不自己推算一份。
///
/// 命令在引擎 isolate 里严格按到达顺序执行，所以：
/// * 「先排期、再查词」不需要调用方自己等装载——查词到达时待装的集合先装完；
/// * 「释放映射后再删文件」不需要借用账本——释放命令回信时句柄已经销毁（BUG-1756）。
///
/// 同步的句柄封装（[FushiDictsEngine]）只在引擎 isolate 与测试里用，两个 barrel 都
/// 不导出它（`package:fushi_dictionary/engine_testing.dart` 才有）。
abstract final class FushiDicts {
  // ── 宿主配置（随引擎 isolate 启动 / 变更时送过去） ─────────────────

  /// 原生库绝对路径覆盖（null = 加载器的默认候选：环境变量、exe 旁、bundle 的 `lib/`、裸名，见
  /// `NativeLibraryLoader`）。点名了就只认那个文件；在**首次用引擎之前**设好，绑定一旦创建就缓存，
  /// 之后再改不会换库。原始 FFI 绑定不对外导出（HBK-AUDIT-098），只开这一个口。
  static String? get nativeLibraryPath =>
      FushidictsFfiBindings.libraryPathOverride;
  static set nativeLibraryPath(String? path) {
    FushidictsFfiBindings.libraryPathOverride = path;
    _EngineClient.configChanged();
  }

  /// 联合过滤器的缓存目录（null = 不落盘，每次装载后在内存里现建）。
  ///
  /// 联合过滤器是原生引擎的派生索引：把全部词典的键并进一份分块 Bloom，一次查库读
  /// 一条缓存行就知道「这个键可能在哪几本词典里」，不必逐本探测。它不改查词结果、
  /// 不改词典目录，文件丢了 / 词典集合变了就自动重建，所以放缓存目录即可（**不要**
  /// 放进词典资源目录：那里的子目录会被当成词典盘点）。宿主在首次装载词典前设好；
  /// 之后才设也只是这一轮用内存版。
  static String? get unionFilterCacheDirectory => _unionFilterCacheDirectory;
  static set unionFilterCacheDirectory(String? directory) {
    _unionFilterCacheDirectory = directory;
    _EngineClient.configChanged();
  }

  static String? _unionFilterCacheDirectory;

  /// 把 zstd 压缩文件 [inPath] 流式解压到 [outPath]（覆盖写）。
  ///
  /// 借本原生库里已经静态链接的 libzstd，不需要任何词典句柄，可在后台 isolate
  /// 里调用。用途：Anki 2.1.50+ 备份里的 `collection.anki21b`。
  ///
  /// 失败抛 [FushiZstdException]；随包原生库还没有这个导出时抛
  /// [UnsupportedError]。
  static void zstdDecompressFile(String inPath, String outPath) {
    final ZstdDecompressFileDart? decompress = lookupZstdDecompressFile();
    if (decompress == null) {
      throw UnsupportedError(
        'fushidicts_zstd_decompress_file is not available in this build',
      );
    }
    final Pointer<Utf8> nativeIn = inPath.toNativeUtf8(allocator: calloc);
    final Pointer<Utf8> nativeOut = outPath.toNativeUtf8(allocator: calloc);
    try {
      final int code = decompress(nativeIn, nativeOut);
      if (code != 0) throw FushiZstdException(code);
    } finally {
      calloc.free(nativeIn);
      calloc.free(nativeOut);
    }
  }

  static List<String>? _cachedTransformJsons;

  /// app 入口用：从 Flutter 资源包读 `assets/transforms/`。纯 Dart 宿主没有资源包，
  /// 调这里只会在日志里留一条「不支持」并保持空变形表——它们应改调
  /// [preloadTransformsFrom]，传自己的读文件函数。
  static Future<void> preloadTransforms() =>
      preloadTransformsFrom(loadBundledTransformAsset);

  /// 用 [loadAsset] 读 `assets/transforms/manifest.json` 与其中列出的每种语言的
  /// `<lang>.json`，缓存起来供之后创建的引擎实例装载（去屈折规则表）。[loadAsset]
  /// 收的是资源键（`assets/transforms/...`），由宿主映射到 rootBundle 或磁盘目录。
  ///
  /// 已装好的引擎不受影响：变形表在下一次装载（新建引擎实例）时装进去。
  static Future<void> preloadTransformsFrom(
    Future<String> Function(String assetKey) loadAsset,
  ) async {
    final List<String> languages;
    try {
      final manifest = await loadAsset('assets/transforms/manifest.json');
      languages = List<String>.from(jsonDecode(manifest) as List);
    } catch (e) {
      fushiDebugPrint('[FushiDicts.preloadTransforms(manifest)] $e');
      return;
    }
    final jsons = <String>[];
    for (final lang in languages) {
      try {
        final json = await loadAsset('assets/transforms/$lang.json');
        jsons.add(json);
      } catch (e) {
        fushiDebugPrint('[FushiDicts.preloadTransforms($lang)] $e');
      }
    }
    _cachedTransformJsons = jsons;
    _EngineClient.configChanged();
  }

  /// [preloadTransforms] 用的资源读取后端：Flutter 宿主 `'rootBundle'`，纯 Dart 宿主
  /// `'none'`（条件 import 选中的分支；测试据此钉住两端各自选对了）。
  static String get transformAssetBackend => kTransformAssetBackend;

  /// 已缓存的变形表份数（null = 从未成功预载）。给宿主自检用。
  static int? get loadedTransformCount => _cachedTransformJsons?.length;

  /// 已预载的变形表 JSON（引擎 isolate 启动时带过去的那一份）。测试直接建
  /// `FushiDictsEngine` 时用它装同一套变形表。
  @visibleForTesting
  static List<String> get debugTransformJsons =>
      _cachedTransformJsons ?? const <String>[];

  // ── 装载 ────────────────────────────────────────────────────────

  /// 把引擎的目标装载集合设为 [spec]——宿主从词典元数据 + 磁盘派生出它，每次可能
  /// 影响装载的元数据写入后交过来。
  ///
  /// 与引擎当前的那份（待装的；没有待装就是已装的那份）**相等就什么都不做**，返回
  /// false。不等才登记为待装，返回 true。「相等」含内容版本
  /// （[EngineLoadSpec.contentStamps]）：同名词典重导入后路径不变、字节变了，版本
  /// 不同，照样重装（BUG-171）。映射被释放 / 引擎被销毁后已装的那份随之作废，下一次
  /// [schedule] 一定登记。
  ///
  /// **只登记、不装载**：装载推迟到下一条要用引擎内容的命令到达时（查词、分词、
  /// 媒体……，或显式的 [loadPendingAsync]）。写元数据是逐本发生的——批量导入 N 本就
  /// 写 N 次——就地重装会把总代价推成 O(N²)；连续登记只有最后一份会被装。
  ///
  /// 命令按发送顺序到达引擎，所以不 `await` 也保证排在之后发出的命令前面。
  static Future<bool> schedule(EngineLoadSpec spec) {
    _replaySpec = spec;
    _contentGeneration++;
    return _EngineClient.instance.request<bool>(_CmdSchedule(spec));
  }

  /// 引擎 isolate 意外退出后重新拉起时要补发的那份 spec（最后一次 [schedule] 的
  /// 入参）；映射被释放 / 引擎被销毁后清空。只服务崩溃恢复，不参与任何判断。
  static EngineLoadSpec? _replaySpec;

  /// 测试观察点：最后一次 [schedule] 交过来的那份 spec（映射释放 / 销毁后为 null）。
  @visibleForTesting
  static EngineLoadSpec? get debugLastScheduledSpec => _replaySpec;

  /// 宿主一侧的「引擎内容代次」：每次 [schedule] / [noteSpecDerivation] 加一。
  ///
  /// [EngineSnapshot.serial] 只在引擎**装好**新集合之后才换代；排期 / 派生登记到装好
  /// 之间，引擎快照还是旧的，但之后发出的内容命令一定按新集合算（内容命令先等派生、
  /// 引擎先装待装的）。宿主侧按句缓存的派生结果（分词）用「这个代次 + 快照代次」当
  /// 有效期：换代之前发出、换代之后才回来的结果不进缓存，也不给换代之后的调用复用。
  static int get contentGeneration => _contentGeneration;
  static int _contentGeneration = 0;

  /// 宿主此刻正在派生的那份 spec（没有时为 null），见 [noteSpecDerivation]。
  static Future<void>? _specDerivation;

  /// 宿主登记「一份新的装载 spec 正在派生」：[derivation] 落定时宿主已经调过
  /// [schedule]（或派生失败、维持原样）。
  ///
  /// 派生要读磁盘（目录在不在、字节是否已物化、内容版本），不能在元数据写入那一帧
  /// 里同步做完；但写入之后发起的命令必须用新集合。登记之后每条要用引擎内容的命令
  /// 都先等 [derivation]，不会跑在派生前面。后登记的取代先登记的——宿主的派生自己
  /// 串行，后一份落定时前一份必然已经落定。**[derivation] 必须有界**（宿主给磁盘
  /// 盘点套预算），否则之后的每一次查词都跟着挂起。
  static void noteSpecDerivation(Future<void> derivation) {
    _contentGeneration++;
    late final Future<void> tracked;
    tracked = derivation
        .then<void>((void _) {}, onError: (Object _) {})
        .whenComplete(() {
          if (identical(_specDerivation, tracked)) _specDerivation = null;
        });
    _specDerivation = tracked;
  }

  static Future<void> _derivationSettled() async {
    while (true) {
      final Future<void>? deriving = _specDerivation;
      if (deriving == null) return;
      await deriving;
    }
  }

  /// 要用引擎内容的命令的出口（见 [_ContentCmd]：闸在类型上，不在这里）。
  static Future<T> _content<T>(_ContentCmd command) =>
      _EngineClient.instance.content<T>(command);

  /// 让引擎跟上最新排期（待装的集合在引擎 isolate 里装完），返回装完后的快照。
  ///
  /// 其它命令到达时本来就会先装，这里给「只想等装完」的调用方（启动流程、要读
  /// [EngineSnapshot.termDictionaryPaths] 的签名对账）。处于 [withMappingsReleased]
  /// 作用域内时不装，待装的留到作用域结束。
  static Future<EngineSnapshot> loadPendingAsync() =>
      _content<EngineSnapshot>(const _CmdSettle());

  /// 引擎最近一次推过来的快照（装载 / 释放 / 销毁各推一次）。读它不发命令、不装载：
  /// 要「跟上最新排期」的那一份，用 [loadPendingAsync] 的返回值。
  static EngineSnapshot get snapshot => _EngineClient.lastSnapshot;

  /// 单测用：不起引擎 isolate，直接换掉「最近一次推过来的快照」。
  @visibleForTesting
  static set debugSnapshot(EngineSnapshot value) =>
      _EngineClient.lastSnapshot = value;

  /// 引擎快照流（广播）。
  static Stream<EngineSnapshot> get snapshots => _EngineClient.snapshots;

  /// 当前已装集合的词典自带样式（[snapshot] 的一部分）。
  static Map<String, String> get dictionaryStyles => snapshot.styles;

  // ── 查询 ────────────────────────────────────────────────────────

  /// 在引擎 isolate 里跑完整个查词（原生 lookup + 转换 + 结果文档 / 投影构建，见
  /// `background_lookup.dart`），调用方只收成品。
  ///
  /// 引擎里没有装任何集合（从未排期 / 已销毁 / 映射保持释放中）时返回 null；被同
  /// lane 的新请求取代 / 引擎关停时 [FushiLookupOutcome.superseded] 为 true。
  static Future<FushiLookupOutcome?> lookup(FushiLookupRequest request) =>
      _EngineClient.instance.submitLookup(request);

  /// 批量最长匹配分词（一条命令切完整批；每段可带读音）。返回与 [texts] 等长的
  /// 列表；引擎里没有装任何集合时返回 null。某段原生分词失败（切出来的总长对不上
  /// 原文）整条命令以引擎里抛的 [StateError] 结束（回信信封带回原对象）——不给
  /// 「这一段没切」的 null 让调用方悄悄退化成逐码元。
  ///
  /// [withReadings] 为 false 时只切分、不逐段查读音（`readings` 为空表）。
  static Future<List<FushiTokenizedText>?> tokenize(
    List<String> texts, {
    bool withReadings = true,
  }) => _content<List<FushiTokenizedText>?>(
    _CmdTokenize(texts, withReadings, scanLength),
  );

  /// 每段文本开头的最长匹配长度（UTF-16 码元；0 = 未命中 / 引擎里没有集合）。
  /// 一条命令处理整批，结果以 [Int32List] 回传。
  static Future<Int32List> matchedLengths(List<String> texts) async {
    final int window = scanLength;
    return _content<Int32List>(
      _CmdMatchLengths(<String>[
        // 引擎只看前 scanLength + 1 个码点：整段余文不必整段过 isolate 边界。
        for (final String t in texts) scanWindowOf(t, scanLength: window),
      ], window),
    );
  }

  /// 单段版的 [matchedLengths]。
  static Future<int> matchedLength(String text) async =>
      (await matchedLengths(<String>[text]))[0];

  /// 批量「只要词频」查询：返回与 [expressions] 等长的列表，每项是该词形的词条
  /// （rules 与 frequencies 齐全，glossaries / pitches 恒为空——原生不解压释义）。
  /// 一条命令处理整批（Anki 卡组按词频重排几千张卡一次过）。
  static Future<List<List<FushiTermResult>>> queryFrequencies(
    List<String> expressions,
  ) => _content<List<List<FushiTermResult>>>(_CmdFrequencies(expressions));

  /// 词典内嵌媒体文件的字节；没有这份文件 / 引擎里没有集合时为 null。
  static Future<Uint8List?> mediaFile(String dictionary, String path) async =>
      (await mediaFiles(<({String dictionary, String path})>[
        (dictionary: dictionary, path: path),
      ]))[0];

  /// 批量版的 [mediaFile]：一条命令取整批，字节经 [TransferableTypedData] 过
  /// isolate 边界（不逐字节拷贝）。返回与 [requests] 等长的列表。
  static Future<List<Uint8List?>> mediaFiles(
    List<({String dictionary, String path})> requests,
  ) async {
    if (requests.isEmpty) return const <Uint8List?>[];
    final List<TransferableTypedData?> out =
        await _content<List<TransferableTypedData?>>(_CmdMedia(requests));
    return <Uint8List?>[
      for (final TransferableTypedData? data in out)
        data?.materialize().asUint8List(),
    ];
  }

  /// 借引擎句柄跑一个后台作业：[job] 在专门的后台 isolate（[kCorpusIngestIsolateName]）
  /// 里执行，拿到一个可同步调用的语料词元函数。[job] 只能捕获可发送的值。
  ///
  /// 借用由引擎 isolate 经手（它 retain 句柄、起作业 isolate、作业结束后 release），
  /// 期间词典重载照常进行——旧句柄等作业归还才销毁；[withMappingsReleased] 会等它。
  /// 引擎里没有装任何集合时不跑 [job]、返回 null。
  static Future<T?> runWithCorpusTerms<T>(
    T Function(FushiCorpusTermsFn terms) job,
  ) async {
    final int window = corpusScanLength;
    final Object? out = await _content<Object?>(
      _CmdBorrowedJob(
        (FushiCorpusTermsFn terms) => job(terms),
        window,
        _BorrowedTerms.corpusTerms,
      ),
    );
    return out as T?;
  }

  /// 同 [runWithCorpusTerms]，但 [job] 拿到的是「每个词元全部候选原形」的函数
  /// （[FushiDictsEngine.lemmaCandidatesAt] 的线格式；查词弹窗「内容内搜索」的变形匹配，
  /// BUG-6226）。窗口与语料同一个（[corpusScanLength]）。
  static Future<T?> runWithLemmaCandidates<T>(
    T Function(FushiLemmaCandidatesFn candidates) job,
  ) async {
    final int window = corpusScanLength;
    final Object? out = await _content<Object?>(
      _CmdBorrowedJob(
        (FushiCorpusTermsFn candidates) => job(candidates),
        window,
        _BorrowedTerms.lemmaCandidates,
      ),
    );
    return out as T?;
  }

  // ── 释放 / 销毁 ─────────────────────────────────────────────────

  /// 销毁引擎（待装的一并丢掉），完成时句柄已销毁、文件映射已解除、借出去的后台
  /// 作业已归还。数据根切换 / 弹窗进程收尾用；之后再 [schedule] 就重新装。
  static Future<void> disposeInstance() {
    _replaySpec = null;
    return _EngineClient.instance.dispose();
  }

  /// 只给测试用：不经 [disposeInstance] / [shutdown] 直接杀掉引擎 isolate，模拟它意外
  /// 死亡（宿主随后收到 onExit、判死）。
  @visibleForTesting
  static void debugKillEngineIsolate() => _EngineClient.debugKill();

  /// 只给测试用：让引擎 isolate 在收到下一条释放命令（[disposeInstance]）时不回信、直接
  /// 退出——确定地造出「释放已发出、等回信时引擎才死」，不靠 kill 与 onExit 的先后。
  @visibleForTesting
  static Future<void> debugDieOnNextDispose() =>
      _EngineClient.debugDieOnNextDispose();

  /// 释放**全部**已加载词典的文件映射（待装的一并丢掉），完成时映射已解除。
  ///
  /// 为什么需要这个：词典加载时，native 侧把每本词典的索引、记录文件、`media.bin` /
  /// `media.idx` 全部常驻映射（`fushidicts_src/query.cpp` 的 `add_dict` →
  /// `memory/memory.cpp` 的 `map_rd`）。Windows 上只要那份 view 还活着，`DeleteFileW`
  /// 一律失败（ERROR_USER_MAPPED_FILE 1224）。**删 / 覆盖词典文件用
  /// [withMappingsReleased]**——只释放不保持的话，中途任何一次查词都会把待装的装回来。
  static Future<void> releaseAllMappings() {
    _replaySpec = null;
    return _EngineClient.instance.request<void>(const _CmdRelease());
  }

  /// 引擎借出去的后台作业与维护扫描全部归还后完成（它们映射着词典文件）。
  static Future<void> whenBackgroundBorrowsSettled() =>
      _EngineClient.instance.request<void>(const _CmdAwaitBorrows());

  /// 在「词典文件映射保持释放」的作用域里跑 [body]：删 / 覆盖词典文件的入口一律用
  /// 这个（BUG-1756）。
  ///
  /// 进入时引擎销毁句柄、等借出去的后台作业归还，然后才跑 [body]。[body] 期间登记
  /// 的 spec（元数据写入逐本触发 [schedule]）只登记、不装载：释放与删除之间隔着好几
  /// 个 await（异步 delete、Windows 上的占用重试），这时任何一次查词都会把待装的装回
  /// 引擎，正被删 / 覆盖的文件又映射上。作用域结束后下一条要用引擎的命令照常装载；
  /// 作用域里到达的查询拿到空结果。
  static Future<T> withMappingsReleased<T>(Future<T> Function() body) async {
    _replaySpec = null;
    _releaseScopes++;
    try {
      await _EngineClient.instance.request<void>(const _CmdHold());
      try {
        return await body();
      } finally {
        await _EngineClient.instance.request<void>(const _CmdUnhold());
      }
    } finally {
      if (--_releaseScopes == 0) {
        _releaseScopesIdle?.complete();
        _releaseScopesIdle = null;
      }
    }
  }

  static int _releaseScopes = 0;
  static Completer<void>? _releaseScopesIdle;

  /// 没有任何 [withMappingsReleased] 作用域时完成（现在就没有则立即完成）。被作用域推迟的
  /// 维护（各报告的 `deferred`）等它之后接着做。
  static Future<void> whenMappingsUsable() => _releaseScopes == 0
      ? Future<void>.value()
      : (_releaseScopesIdle ??= Completer<void>()).future;

  /// 让引擎丢掉原始结果缓存。正常情况下缓存已按引擎实例代次失效，这里给「查词
  /// 结果缓存整体失效」的调用点（词典元数据变更）一个对称的入口。
  static void clearBackgroundLookupCache() =>
      _EngineClient.postIfRunning(const _CmdClearCache());

  /// 停掉引擎 isolate（引擎随之销毁；未开始的查词以「已作废」结束）。下一条命令会
  /// 重新拉起一个空引擎——测试收尾与进程退出前用。
  static Future<void> shutdown() {
    _replaySpec = null;
    _specDerivation = null;
    return _EngineClient.shutdown();
  }

  // ── 词典目录维护（不需要句柄，但映射着词典文件） ───────────────────

  /// 给已导入的释义词典补写 `redirect_glossary.flag`（原生 `fushidicts_ensure_redirect_flag`）。
  ///
  /// 为什么要补：装载（`add_term_dict`）只读这份标记、不扫描；缺标记的旧词典查询期
  /// 只能逐条检测纯重定向 glossary。新导入的词典由导入端写好标记，这里只处理存量。
  /// 标记在**下一次装载**时生效，本函数不重载引擎。
  ///
  /// 逐本在引擎 isolate 起的维护 isolate 里跑（单本整本扫描最多约 1 s）。与删 / 覆盖
  /// 词典串行（Windows 上扫描期间映射着索引与记录文件，删不掉）：
  /// * 每本扫描都登记在引擎的借用账本里，[withMappingsReleased] 会等在跑的那一本；
  /// * 处于 [withMappingsReleased] 作用域内时不再开始新的一本，本轮剩下的标为
  ///   [FushiRedirectFlagReport.deferred]（下次调用再补）；
  /// * 开始前目录已不存在（刚被删）的跳过。
  ///
  /// 随包原生库没有这个导出时以维护 isolate 里抛的 [NativeLibraryUnavailableError] 结束（回信
  /// 信封带回原对象；宿主 isolate 不为查导出加载原生库）。
  static Future<FushiRedirectFlagReport> ensureRedirectFlags(
    List<String> termDictDirs,
  ) async {
    final Map<String, int> results = <String, int>{};
    final List<String> deferred = <String>[];
    for (int i = 0; i < termDictDirs.length; i++) {
      final String dir = termDictDirs[i];
      final Object? code = await _EngineClient.instance.request<Object?>(
        _CmdMaintain(_Maintenance.redirectFlag, dir),
      );
      if (code == null) {
        deferred.addAll(termDictDirs.sublist(i));
        break;
      }
      if (code is! int) continue; // 目录已不存在
      results[dir] = code;
    }
    return FushiRedirectFlagReport(results: results, deferred: deferred);
  }

  /// 把存量词典原地升级到当前磁盘格式（原生 `fushidicts_upgrade_dictionary`，语义见
  /// `native/fushidicts/fushidicts_include/fushidicts/upgrade.hpp`）。
  ///
  /// 原生侧只创建新文件再改名提交、不碰已有文件，所以引擎正装着这本词典时也能调；
  /// 新格式在**下一次装载**时才生效，本函数不重载引擎。旧文件被映射着（Windows）删不
  /// 掉时留到引擎释放之后的下一次调用（返回 [FushiDictUpgradeOutcome.upToDate] 的
  /// 那一支）再清。文件布局全是原生侧的事，Dart 只看返回码。
  ///
  /// 串行化与 [ensureRedirectFlags] 完全同一套；处于映射释放作用域内时不再开始新的
  /// 一本，剩下的进 [FushiDictUpgradeReport.deferred]；开始前目录已不存在的跳过（不进
  /// 结果、不回调进度）。
  ///
  /// [onProgress] 每本跑完回调一次：`done` 是这本在 [dictDirs] 里的序号 + 1（跳过的
  /// 目录照样占位，所以 `done / total` 单调、最后一本落在 total），`total` 恒为
  /// `dictDirs.length`。
  ///
  /// 随包原生库没有这个导出时以 [NativeLibraryUnavailableError] 结束（同 [ensureRedirectFlags]）。
  static Future<FushiDictUpgradeReport> upgradeDictionaryFormats(
    List<String> dictDirs, {
    FushiDictUpgradeProgress? onProgress,
  }) {
    return _runPerDictionary(dictDirs, _Maintenance.upgrade, onProgress);
  }

  /// 只检查 + 清理（原生 `fushidicts_tidy_dictionary`）：已是新格式的词典顺带清掉遗留
  /// 旧文件、把完成标记换成新名字（[FushiDictUpgradeOutcome.upToDate]）；旧式词典**一个
  /// 字节都不写**，报 [FushiDictUpgradeOutcome.pending]，由宿主征得用户同意后再交给
  /// [upgradeDictionaryFormats]（拍板台 pr3554：升级会整本改写用户词典目录，先提示）。
  ///
  /// 串行化、作用域 deferred、进度回调口径与 [upgradeDictionaryFormats] 完全相同，
  /// 缺导出时同样以 [NativeLibraryUnavailableError] 结束。
  static Future<FushiDictUpgradeReport> tidyDictionaryFormats(
    List<String> dictDirs, {
    FushiDictUpgradeProgress? onProgress,
  }) {
    return _runPerDictionary(dictDirs, _Maintenance.tidy, onProgress);
  }

  static Future<FushiDictUpgradeReport> _runPerDictionary(
    List<String> dictDirs,
    _Maintenance kind,
    FushiDictUpgradeProgress? onProgress,
  ) async {
    final Map<String, FushiDictUpgradeOutcome> results =
        <String, FushiDictUpgradeOutcome>{};
    final List<String> deferred = <String>[];
    for (int i = 0; i < dictDirs.length; i++) {
      final String dir = dictDirs[i];
      final Object? code = await _EngineClient.instance.request<Object?>(
        _CmdMaintain(kind, dir),
      );
      if (code == null) {
        deferred.addAll(dictDirs.sublist(i));
        break;
      }
      if (code is! int) continue; // 目录已不存在
      final FushiDictUpgradeOutcome outcome = FushiDictUpgradeOutcome.fromCode(
        code,
      );
      results[dir] = outcome;
      onProgress?.call(i + 1, dictDirs.length, dir, outcome);
    }
    return FushiDictUpgradeReport(results: results, deferred: deferred);
  }

  /// 显式确认原生库可用：引擎 isolate 加载原生库并绑定全部符号，失败（各候选都 dlopen 不了 /
  /// 符号缺失）以唯一加载器抛的 [NativeLibraryUnavailableError] 结束（经回信信封原样带回；
  /// `ArgumentError` 只是它记下的某个候选的失败原因）。不建句柄、不碰词典目录。
  /// 纯 Dart 宿主（无头服务端、`dict add`）在用引擎之前调一次，让缺库在启动时暴露。
  static Future<void> ensureNativeLibrary() =>
      _EngineClient.instance.request<void>(const _CmdNativeReady());

  /// 探一本已写好的词典目录的盘上内容（原生单一真相，与它声明的类型无关），返回位
  /// 掩码：bit0（0x1）= 有释义记录，bit1（0x2）= 有汉字记录，读不了为 0。用于把混合
  /// 词典同时分进两个桶，以及给旧 detect_type 误判的存量词典做类型自愈。
  ///
  /// 引擎 isolate 的维护命令（与 [ensureRedirectFlags] 同一套：在维护 isolate 里跑、
  /// 登记在借用账本里，[withMappingsReleased] 会等它）。纯 kanji 词典要把整张 hash 表
  /// 扫完，所以不在宿主 isolate 上同步做。返回 null = 这次没探：目录已不存在，或处于
  /// 映射释放作用域内（不落「探过」标记，下次再探）。原生库加载失败以
  /// [NativeLibraryUnavailableError] 结束。
  static Future<int?> probeDictContent(String dir) async {
    final Object? out = await _EngineClient.instance.request<Object?>(
      _CmdMaintain(_Maintenance.probeContent, dir),
    );
    return out is int ? out : null;
  }

  /// 读一本词典记录文件头的 meta mode 串，解出它实际是不是 freq / pitch 词典
  /// （[decodeDictTypeFromBlobHeader]）——term 词典的类型回填迁移用。
  ///
  /// 与 [probeDictContent] 同一条维护命令通道（维护 isolate 里读盘、登记在借用账本里）。
  /// 返回 null = 这次没探（目录 / 记录文件不在、文件不足一个头、映射释放作用域内）；
  /// 否则 `type` 是解出的类型（不是 freq / pitch 时为 null）。读盘失败以维护 isolate
  /// 里抛的原异常（`FileSystemException`）结束。
  static Future<({DictionaryType? type})?> probeDictMetaType(String dir) async {
    final Object? out = await _EngineClient.instance.request<Object?>(
      _CmdMaintain(_Maintenance.metaType, dir),
    );
    return out is ({DictionaryType? type}) ? out : null;
  }

  // ── 词典翻阅（spec docs/specs/2026-12-10-mdx-browse-mode.md §5.2） ─────────
  //
  // 读内容的都是引擎 isolate 的内容命令（先装完待装集合）；Dart 不持键表镜像，列表按
  // 窗口取。[hiddenKeyPrefixes]：翻阅里隐藏的键（原始键的字节前缀，区分大小写，按词典
  // 配置；spec 待决 D17）——检索 / 窗口 / 分段 / 付録都排除，[headwordRecords] 与查词不
  // 受影响。只是查询参数，不改索引、不触发重建；同一份配置在原生侧按（词典, 前缀表）缓存。

  /// [scope]：在词头里找（默认），或在词典自带的某一栏里找（慣用句 / 用例 / ……，哪本有
  /// 哪几栏见 [headwordTraits]；没有这一栏的词典不出组）。那些栏的行带 [HeadwordRow.text]
  /// 与 [HeadwordRow.anchor]，查询词用空格分开时取都命中的。
  ///
  /// 按 [dictionaries] 的顺序逐本检索键表（前方 / 完全 / 后方 / 部分一致、通配），
  /// 每本一组，每组最多 [rowsPerDictionary] 行。只含索引就绪且有命中的
  /// 词典——要提示「正在建立索引」另调 [headwordStates]。
  ///
  /// [channel]（见 [HeadwordSearchChannel]）：给了就是「同通道新请求取代旧请求」——发出
  /// 前在本 isolate 直接作废该通道上此前的检索（含正在引擎里跑的那次，它提前结束并以
  /// [HeadwordSearchResult.superseded] 返回）。[hiddenKeyPrefixes]：词典名 → 隐藏前缀。
  static Future<HeadwordSearchResult> headwordSearch(
    String query, {
    required List<String> dictionaries,
    HeadwordScope scope = HeadwordScope.headword,
    HeadwordMatch match = HeadwordMatch.prefix,
    int rowsPerDictionary = 50,
    Map<String, List<String>> hiddenKeyPrefixes =
        const <String, List<String>>{},
    int? channel,
  }) async {
    final int ticket = channel == null ? 0 : headwordCancel(channel);
    final bool anyHidden = dictionaries.any(
      (String d) => (hiddenKeyPrefixes[d] ?? const <String>[]).isNotEmpty,
    );
    return _content<HeadwordSearchResult>(
      _CmdHeadwordSearch(
        query: query,
        scope: scope.code,
        match: match.code,
        dictionaries: List<String>.of(dictionaries),
        hidden: anyHidden
            ? <List<String>>[
                for (final String d in dictionaries)
                  List<String>.of(hiddenKeyPrefixes[d] ?? const <String>[]),
              ]
            : const <List<String>>[],
        rowsPerDictionary: rowsPerDictionary < 0 ? 0 : rowsPerDictionary,
        channel: channel ?? -1,
        ticket: ticket,
      ),
    );
  }

  /// 作废 [channel] 上此前发出的全部检索（正在跑的那次提前结束），返回下一次检索的
  /// 票据。原生侧进程全局、不需要句柄，所以在调用方 isolate 上同步执行——经引擎
  /// isolate 转发的话，它只能排在要取消的那次检索之后。离开翻阅页等「不再要结果」时
  /// 也可直接调。随包库缺这个导出时抛 [NativeLibraryUnavailableError]。
  static int headwordCancel(int channel) {
    final HeadwordCancelDart cancel = _headwordCancelFn ??= _required(
      lookupHeadwordCancel(),
      'fushidicts_headword_cancel',
    );
    return cancel(channel);
  }

  static HeadwordCancelDart? _headwordCancelFn;

  /// 以 [rank] 为中心的可见行：中心取 rank >= [rank] 的第一个可见行，其前 [before] 行、
  /// 其后 [after] 行（每侧最多 10000），按 rank 升序。上一条 / 下一条 = `before: 1` /
  /// `after: 1`；列表滚动按块取（一次几十到几百行）。
  static Future<List<HeadwordRow>> headwordWindow(
    String dictionary,
    int rank, {
    int before = 0,
    int after = 0,
    List<String> hiddenKeyPrefixes = const <String>[],
  }) => _content<List<HeadwordRow>>(
    _CmdHeadwordWindow(
      dictionary,
      rank,
      before,
      after,
      List<String>.of(hiddenKeyPrefixes),
    ),
  );

  /// 原始键 [key] 在 [dictionary] 键表里的 rank（别名给规范行；规范行被隐藏时给顶替它的
  /// 代表别名；[key] 自己被隐藏时仍给它的 rank，从它开窗口落到其后第一个可见行）。
  /// null = 没有这个键（含付録键）/ 不可翻阅。桥、书签、历史、`entry://` 用它定位。
  static Future<int?> headwordLocate(
    String dictionary,
    String key, {
    List<String> hiddenKeyPrefixes = const <String>[],
  }) => _content<int?>(
    _CmdHeadwordLocate(dictionary, key, List<String>.of(hiddenKeyPrefixes)),
  );

  /// 按首字分段（只含有可见行的桶，计数只数可见行）。
  static Future<List<HeadwordSection>> headwordSections(
    String dictionary, {
    List<String> hiddenKeyPrefixes = const <String>[],
  }) => _content<List<HeadwordSection>>(
    _CmdHeadwordSections(dictionary, List<String>.of(hiddenKeyPrefixes)),
  );

  /// 付録按组分好（目录页在前，其余按词典文件里的先后；组内按页号）。
  static Future<List<SpecialKeyGroup>> headwordSpecialKeys(
    String dictionary, {
    List<String> hiddenKeyPrefixes = const <String>[],
  }) => _content<List<SpecialKeyGroup>>(
    _CmdHeadwordSpecialKeys(dictionary, List<String>.of(hiddenKeyPrefixes)),
  );

  /// [key] 的全部记录的释义（HTML），按记录偏移序；别名键给目标内容。经
  /// `key.index` 精确定位，不需要 `headwords.index`、不受隐藏前缀影响——但词典要在
  /// 引擎里、索引就绪（[headwordStates] 为 ready）。
  static Future<List<String>> headwordRecords(String dictionary, String key) =>
      _content<List<String>>(_CmdHeadwordRecords(dictionary, key));

  /// 「关于」：导入时从 MDX 头部 Description 写出的
  /// `description.html`（HTML）。空串 = 词典本来就没有简介；null = 不认识这本，或它是
  /// 开始保留简介之前导入的（spec §3.8：重新导入才有）。
  static Future<String?> headwordDescription(String dictionary) =>
      _content<String?>(_CmdHeadwordDescription(dictionary));

  /// 每本词典随包声明的翻阅特征（能检索哪几栏、是不是竖排），键与 [dictionaries] 相同。
  static Future<Map<String, HeadwordTraits>> headwordTraits(
    List<String> dictionaries,
  ) => _content<Map<String, HeadwordTraits>>(
    _CmdHeadwordTraits(List<String>.of(dictionaries)),
  );

  /// 每本词典能不能翻阅（[HeadwordIndexState]），键与 [dictionaries] 相同。
  static Future<Map<String, HeadwordIndexState>> headwordStates(
    List<String> dictionaries,
  ) => _content<Map<String, HeadwordIndexState>>(
    _CmdHeadwordStates(List<String>.of(dictionaries)),
  );

  /// 把 [dictDir] 标成「声明了竖排」（[HeadwordTraits.vertical]），与导入端认出
  /// `settings.ini` 的 `direction = vertical` 时写的是同一个文件。目录不在或已经标过就不动，
  /// 返回这次有没有写。原生侧打开词典时读一次并缓存，所以要在装载它之前写。
  static Future<bool> declareVertical(String dictDir) async {
    final File flag = File('$dictDir/$kVerticalTextFlagFile');
    if (!await Directory(dictDir).exists() || await flag.exists()) return false;
    await flag.writeAsString('1', flush: true);
    return true;
  }

  /// 给已导入的词典补建 `headwords.index`（原生 `fushidicts_ensure_headword_index`；新导入
  /// 的由导入端写好，这里只处理存量 / 失效的）。建好后同一引擎下一次翻阅调用即可用，
  /// 不重载引擎。没有词条记录的（频率 / 音高等）报 [HeadwordIndexOutcome.unsupported]、
  /// 只看第一条记录就返回。
  ///
  /// 逐本在引擎 isolate 起的维护 isolate 里跑（大辞林约 10 s、峰值私有内存约 185 MiB）；
  /// 串行化、映射释放作用域内推迟、开始前目录已不存在则跳过，与 [ensureRedirectFlags]
  /// 完全同一套。随包库缺这个导出时以 [NativeLibraryUnavailableError] 结束。
  static Future<HeadwordIndexReport> ensureHeadwordIndexes(
    List<String> dictDirs,
  ) async {
    final Map<String, HeadwordIndexOutcome> results =
        <String, HeadwordIndexOutcome>{};
    final List<String> deferred = <String>[];
    for (int i = 0; i < dictDirs.length; i++) {
      final String dir = dictDirs[i];
      final Object? code = await _EngineClient.instance.request<Object?>(
        _CmdMaintain(_Maintenance.headwordIndex, dir),
      );
      if (code == null) {
        deferred.addAll(dictDirs.sublist(i));
        break;
      }
      if (code is! int) continue; // 目录已不存在
      results[dir] = HeadwordIndexOutcome.fromCode(code);
    }
    return HeadwordIndexReport(results: results, deferred: deferred);
  }

  /// 给已导入的 MDX 类词典的 `styles.css` 补写第一行的「已内联样式表」标记（原生
  /// `fushidicts_ensure_inlined_stylesheets`；新导入的由导入端写好，这里只处理存量）：
  /// `/* fushi-inlined-stylesheets: ["style.css"] */`。弹窗据此跳过释义里指向这些名字的
  /// `<link>`（它们已内联进 styles.css、不在媒体库里，去取只会 404）。
  ///
  /// 没有 styles.css / 已有标记的原生侧只读一个文件就返回，不是简单词典（Yomitan 等）的报
  /// [InlinedStylesheetsOutcome.notApplicable]、不动。标记在**下一次装载**时生效，本函数
  /// 不重载引擎。串行化、映射释放作用域内推迟、开始前目录已不存在则跳过，与
  /// [ensureRedirectFlags] 完全同一套。随包库缺这个导出时以 [NativeLibraryUnavailableError]
  /// 结束。
  static Future<InlinedStylesheetsReport> ensureInlinedStylesheetMarkers(
    List<String> dictDirs,
  ) async {
    final Map<String, InlinedStylesheetsOutcome> results =
        <String, InlinedStylesheetsOutcome>{};
    final List<String> deferred = <String>[];
    for (int i = 0; i < dictDirs.length; i++) {
      final String dir = dictDirs[i];
      final Object? code = await _EngineClient.instance.request<Object?>(
        _CmdMaintain(_Maintenance.inlinedStylesheets, dir),
      );
      if (code == null) {
        deferred.addAll(dictDirs.sublist(i));
        break;
      }
      if (code is! int) continue; // 目录已不存在
      results[dir] = InlinedStylesheetsOutcome.fromCode(code);
    }
    return InlinedStylesheetsReport(results: results, deferred: deferred);
  }

  // ── import (static, no handle needed) ───────────────────────────
  // The C++ side spawns a pthread with 32 MB stack to handle deep
  // recursion in zip/JSON parsing, so this can safely run in any isolate.
  static Future<FushiImportResult> importDictionary(
    String zipPath,
    String outputDir, {
    String breadcrumbDir = '',
  }) async {
    // 宿主指定的原生库绝对路径是 isolate 局部的静态量，新 isolate 里要重新带上，
    // 否则后台导入按裸名 dlopen（无头服务端的 bundle/lib 不在系统搜索路径上）。
    final String? libraryPath = FushidictsFfiBindings.libraryPathOverride;
    return runIsolateWithRoots(() {
      FushidictsFfiBindings.libraryPathOverride = libraryPath;
      FushiDictsEngine._bindings ??= FushidictsFfiBindings();
      final zp = zipPath.toNativeUtf8(allocator: calloc);
      final od = outputDir.toNativeUtf8(allocator: calloc);
      // TODO-892: native writes a synchronous '.import_step' crash breadcrumb
      // into this fixed directory; empty string disables it.
      final bc = breadcrumbDir.toNativeUtf8(allocator: calloc);
      try {
        final r = FushiDictsEngine._bindings!.import_(zp, od, bc);
        final rPtr = calloc<FfiImportResult>();
        rPtr.ref = r;
        try {
          // Error/early-return branches in native fushidicts_import can leave
          // detected_type/title/error NULL; guard every conversion so a failed
          // import reports cleanly instead of crashing on null deref
          // (HBK-AUDIT-032).
          return FushiImportResult(
            success: r.success != 0,
            title: _utf8OrEmpty(r.title),
            termCount: r.termCount,
            metaCount: r.metaCount,
            freqCount: r.freqCount,
            pitchCount: r.pitchCount,
            mediaCount: r.mediaCount,
            kanjiCount: r.kanjiCount,
            detectedType: _utf8OrEmpty(r.detectedType),
            error: _utf8OrEmpty(r.error),
          );
        } finally {
          FushiDictsEngine._bindings!.freeImportResult(rPtr);
          calloc.free(rPtr);
        }
      } finally {
        calloc.free(zp);
        calloc.free(od);
        calloc.free(bc);
      }
    });
  }

  static const int defaultMaxResults = 16;

  // ── 扫描窗口长度（反馈 ezCjUoU2QM） ──────────────────────────────
  //
  // 一次查词 / 分词最多从查询串开头取几个码点当最长候选（原生 `scan_candidates` 的
  // scan_length）。查词、匹配长度、分词读 [scanLength]（随当前查词语言），语料词元读
  // [corpusScanLength]（与语言无关）；后台 isolate 不读两个 reader（isolate 局部），
  // 由提交方在本 isolate 上取好值带过去。
  //
  // 出厂值按查词语言分（用户 2026-12-14 拍板）：英语 / 印地语 32、其余 16。用户手动
  // 设过就一律用设置值。

  /// 出厂值（日语等；Yomitan 默认）。英语 / 印地语见 [englishDefaultScanLength] /
  /// [hindiDefaultScanLength]。
  static const int defaultScanLength = 16;

  /// 英语的出厂值：英语按字母计码点，多词词条动辄十几到二十几个码点。短语首词点击
  /// 回测（LDOCE5++）里 16 截断了 21% 的多词词条（"looked forward to" 17 码点），
  /// 32 降到 0.8%。
  static const int englishDefaultScanLength = 32;

  /// 印地语的出厂值：天城文辅音与元音附标（matra）/ halant 各占一个 UTF-16 码元，
  /// 多词习语与复合动词（如 "इंतज़ार कर रहा" / "इस्तेमाल कर रही"）常超过 16 码点，
  /// 32 可完整容纳常见复合动词与多词短语。
  static const int hindiDefaultScanLength = 32;

  /// [languageTag]（BCP 47，如 `en` / `en-GB` / `hi` / `hi-IN` / `ja`；null / 空 =
  /// 语言未知）的出厂窗口：英语 [englishDefaultScanLength]、印地语
  /// [hindiDefaultScanLength]，其余（含未知）[defaultScanLength]。
  static int defaultScanLengthFor(String? languageTag) {
    final String primary = (languageTag ?? '')
        .trim()
        .split(RegExp('[-_]'))
        .first
        .toLowerCase();
    if (primary == 'en') return englishDefaultScanLength;
    if (primary == 'hi') return hindiDefaultScanLength;
    return defaultScanLength;
  }

  /// 不带窗口后缀的缓存键 / 语料指纹对应的窗口。旧键当初在窗口 16 下省略后缀，
  /// 必须钉在 16、不随出厂值变：出厂值按语言分以后「出厂值」不再是单个数，旧语料
  /// 指纹 / 缓存也不能因为某种语言的出厂值不同被当成另一窗口的结果复用。
  static const int unsuffixedCacheScanLength = 16;

  /// 下限：再短会把常见长词（片假名外来语、复合词接活用）切断，省下的开销也有限。
  static const int minScanLength = 8;

  /// 上限：查词与分词在每个位置的候选数随窗口线性增长（每个候选都要过一遍变形还原
  /// 与索引探查），32 = 出厂值两倍的开销封顶；词典里超过 32 个码点的词条极少。
  static const int maxScanLength = 32;

  /// 把任意整数收进 [minScanLength]..[maxScanLength]。
  static int clampScanLength(int value) =>
      value.clamp(minScanLength, maxScanLength);

  /// 宿主装配点：按**当前查词语言**读生效的扫描窗口（app 在偏好可读时绑到偏好上）。
  /// 没装配的宿主（服务端、测试）读出厂值。isolate 局部。
  static int Function() scanLengthReader = _defaultScanLengthReader;

  /// 宿主装配点：与语言无关的窗口（用户设置值，没设为 [defaultScanLength]），给语料
  /// 词元用——语料跨全库多种语言，若随当前查词语言走，开英文书 / 日文书来回切换就会
  /// 让语料指纹来回变、整库重建。没装配的宿主读出厂值。isolate 局部。
  static int Function() corpusScanLengthReader = _defaultScanLengthReader;

  static int _defaultScanLengthReader() => defaultScanLength;

  /// 当前生效的扫描窗口长度（已夹到合法区间）。
  static int get scanLength => clampScanLength(scanLengthReader());

  /// 语料词元的扫描窗口（已夹到合法区间），见 [corpusScanLengthReader]。
  static int get corpusScanLength => clampScanLength(corpusScanLengthReader());

  /// [text] 的前 [scanLength] + 1 个码点（引擎结果只依赖这一段）。
  @visibleForTesting
  static String scanWindowOf(
    String text, {
    int scanLength = defaultScanLength,
  }) {
    int units = 0;
    int codePoints = 0;
    while (units < text.length && codePoints <= scanLength) {
      final int unit = text.codeUnitAt(units);
      final bool surrogatePair =
          unit >= 0xD800 &&
          unit <= 0xDBFF &&
          units + 1 < text.length &&
          (text.codeUnitAt(units + 1) & 0xFC00) == 0xDC00;
      units += surrogatePair ? 2 : 1;
      codePoints++;
    }
    return units == text.length ? text : text.substring(0, units);
  }
}

// ── 引擎 isolate 一侧：原生句柄的同步封装 ─────────────────────────────

/// 一个原生 fushidicts 句柄的同步封装。**只在引擎 isolate（`engine_isolate.dart`）与
/// 测试里实例化**——宿主代码拿不到它（两个 barrel 都 `hide`，只有
/// `package:fushi_dictionary/engine_testing.dart` 导出），所以宿主 isolate 上不可能
/// 出现同步的词典 FFI。宿主走 [FushiDicts] 的命令。
class FushiDictsEngine {
  // ── lifecycle ──────────────────────────────────────────────────

  FushiDictsEngine() {
    _bindings ??= FushidictsFfiBindings();
    final Pointer<Void> handle = _bindings!.create();
    // BUG-2110：FFI 闸门把 native 抛出的异常收敛成「返回零值」，于是 create 失败
    // 现在返回 nullptr 而不再 terminate。nullptr 是个**非 null 的 Pointer 对象**，
    // `_handle!` 拦不住它；放行下去每个导出都无条件解引用 handle → SIGSEGV，而
    // ffi_guard 接不住信号。在入口判掉，把不可诊断的段错误换成可诊断的异常。
    // 原生库是硬依赖：库在、引擎却起不来，与加载失败同属部署 / 原生侧缺陷，不当业务失败吞掉重试。
    if (handle == nullptr) {
      throw NativeLibraryUnavailableError(
        kFushiDictsSpec.name,
        'fushidicts_create returned nullptr',
      );
    }
    _handle = handle;
  }
  static FushidictsFfiBindings? _bindings;
  Pointer<Void>? _handle;

  /// 引擎实例代次：每个新实例一个新号。原始结果缓存与宿主的分词缓存按它整体失效
  /// ——词典集合的任何变化都换新实例。不用句柄地址：旧句柄释放后新句柄可能复用
  /// 同一地址。
  final int serial = ++_serialCounter;
  static int _serialCounter = 0;

  /// 按 [spec] 建一个装好的引擎：变形表、四桶词典、联合过滤器。任何一步抛异常都把
  /// 半成品销毁后原样抛出。
  ///
  /// [spec] 的 `termLanguages`：term 词典路径 → 词头语言（BCP-47）。语言是**装载时**
  /// 交给引擎的属性——标了语言的词典只接受本语言变形表还原出来的词形（英语词典不再
  /// 被阿尔巴尼亚语的规则查到 Our → O）；查词调用本身不带语言，所以改了某本词典的
  /// 语言要重新装载。不在表里的词典当未标注。
  factory FushiDictsEngine.load(
    EngineLoadSpec spec, {
    List<String> transforms = const <String>[],
    String? unionFilterCacheDirectory,
  }) {
    final FushiDictsEngine engine = FushiDictsEngine();
    try {
      transforms.forEach(engine.loadTransforms);
      for (final String p in spec.termPaths) {
        engine.addTermDict(p, language: spec.termLanguages[p]);
      }
      spec.freqPaths.forEach(engine.addFreqDict);
      spec.pitchPaths.forEach(engine.addPitchDict);
      spec.kanjiPaths.forEach(engine.addKanjiDict);
      engine.prepareUnionFilter(unionFilterCacheDirectory);
    } on Object {
      engine.dispose();
      rethrow;
    }
    return engine;
  }

  /// 装完一套词典后让原生引擎在它自己的后台线程里备好联合过滤器。立刻返回；建好之前
  /// 查词照走各词典自己的过滤器，结果相同。引擎销毁时原生侧会叫停并收回那条线程。
  void prepareUnionFilter(String? cacheDirectory) {
    final Pointer<Void>? handle = _handle;
    if (handle == null) return;
    final Pointer<Utf8> dir = (cacheDirectory ?? '').toNativeUtf8(
      allocator: calloc,
    );
    try {
      _bindings!.prepareUnionFilter(handle, dir, 0);
    } finally {
      calloc.free(dir);
    }
  }

  /// 联合过滤器是否已就绪（给测试 / 诊断观测；查词不需要等它）。
  bool get unionFilterReady {
    final Pointer<Void>? handle = _handle;
    return handle != null && _bindings!.unionFilterState(handle) == 2;
  }

  /// 销毁本实例的原生句柄。
  ///
  /// 原生 `fushidicts_destroy` 只还掉本实例持有的那个引用：借给后台作业的引用
  /// （[retainForJob]）还没归还时，句柄等最后一个归还才真正销毁、解除文件映射。
  void dispose() {
    if (_handle != null) {
      _bindings!.destroy(_handle!);
      _handle = null;
    }
  }

  /// 借一个引用给后台作业 isolate：返回句柄地址，作业结束后必须 [releaseJob]。
  /// 已 dispose 时返回 null。只由引擎 isolate 调。
  int? retainForJob() {
    final Pointer<Void>? handle = _handle;
    if (handle == null || _bindings!.retain(handle) != 1) return null;
    return handle.address;
  }

  /// 归还 [retainForJob] 借出的引用。
  static void releaseJob(int address) {
    _bindings!.release(Pointer<Void>.fromAddress(address));
  }

  // ── dict loading ────────────────────────────────────────────────
  /// 本实例按装载顺序装进来的释义词典目录。「我库里的例句」按它算词元归一口径的签名
  /// （词典换了，旧索引里的词典形就过期了）。
  List<String> get termDictionaryPaths =>
      List<String>.unmodifiable(_termDictionaryPaths);
  final List<String> _termDictionaryPaths = <String>[];

  /// 一批句子的语料词元（原生 `fushidicts_corpus_terms`，一次 FFI 处理整批），返回原生
  /// 线格式的原样字节（`N × {u32 M, M × {u32 start16, u32 len16, str 词典形}}`），交给
  /// native/fushi_corpus 直接解析，Dart 不解码。
  ///
  /// 随包原生库没有这个导出时抛 [UnsupportedError]；原生失败抛 [StateError]。
  Uint8List corpusTerms(int scanLength, List<String> sentences) =>
      corpusTermsAt(_handle!.address, scanLength, sentences);

  /// [corpusTerms] 的本体，按句柄地址调：后台作业 isolate 拿着 [retainForJob] 借来
  /// 的地址用它（调用前先在该 isolate 设好 [FushidictsFfiBindings.libraryPathOverride]）。
  static Uint8List corpusTermsAt(
    int address,
    int scanLength,
    List<String> sentences,
  ) => _batchTermsAt(
    'fushidicts_corpus_terms',
    lookupCorpusTerms(),
    address,
    scanLength,
    sentences,
  );

  /// 一批文本每个词元的**全部**候选原形（原生 `fushidicts_lemma_candidates`，查词弹窗
  /// 「内容内搜索」的变形匹配，BUG-6226），返回原生线格式的原样字节（`N × {u32 M,
  /// M × {u32 start16, u32 len16, u32 K, K × str 原形}}`）。用法、调用约定与
  /// [corpusTermsAt] 相同（后台作业 isolate 拿借来的句柄地址调）。
  ///
  /// 随包原生库没有这个导出时抛 [UnsupportedError]；原生失败抛 [StateError]。
  static Uint8List lemmaCandidatesAt(
    int address,
    int scanLength,
    List<String> sentences,
  ) => _batchTermsAt(
    'fushidicts_lemma_candidates',
    lookupLemmaCandidates(),
    address,
    scanLength,
    sentences,
  );

  /// [corpusTermsAt] / [lemmaCandidatesAt] 共用的封送：两个导出同签名、同输入格式
  /// （`u32 N, N × {u32 字节数, UTF-8}`），只是输出线格式不同。
  static Uint8List _batchTermsAt(
    String symbol,
    ({CorpusTermsDart corpusTerms, FreeBytesDart freeBytes})? fns,
    int address,
    int scanLength,
    List<String> sentences,
  ) {
    if (fns == null) {
      throw UnsupportedError('$symbol is not available in this build');
    }
    final List<Uint8List> encoded = <Uint8List>[
      for (final String s in sentences) utf8.encode(s),
    ];
    int total = 4;
    for (final Uint8List e in encoded) {
      total += 4 + e.length;
    }
    final Pointer<Uint8> input = calloc<Uint8>(total);
    final Pointer<Pointer<Uint8>> out = calloc<Pointer<Uint8>>();
    final Pointer<Int32> outLen = calloc<Int32>();
    try {
      final Uint8List view = input.asTypedListOutOfLine(total);
      final ByteData data = ByteData.sublistView(view);
      data.setUint32(0, encoded.length, Endian.little);
      int at = 4;
      for (final Uint8List e in encoded) {
        data.setUint32(at, e.length, Endian.little);
        view.setRange(at + 4, at + 4 + e.length, e);
        at += 4 + e.length;
      }
      final int status = fns.corpusTerms(
        Pointer<Void>.fromAddress(address),
        input,
        total,
        scanLength,
        out,
        outLen,
      );
      if (status != 0) {
        throw StateError('$symbol failed ($status)');
      }
      try {
        return Uint8List.fromList(out.value.asTypedListOutOfLine(outLen.value));
      } finally {
        fns.freeBytes(out.value);
      }
    } finally {
      calloc.free(input);
      calloc.free(out);
      calloc.free(outLen);
    }
  }

  /// [language]：这本词典词头的语言（BCP-47），null / 空 = 未标注。
  void addTermDict(String path, {String? language}) {
    _termDictionaryPaths.add(path);
    final String tag = language?.trim() ?? '';
    final p = path.toNativeUtf8(allocator: calloc);
    final Pointer<Utf8> l = tag.isEmpty
        ? nullptr
        : tag.toNativeUtf8(allocator: calloc);
    try {
      if (l == nullptr) {
        _bindings!.addTermDict(_handle!, p);
      } else {
        _bindings!.addTermDictWithLanguage(_handle!, p, l);
      }
    } finally {
      calloc.free(p);
      if (l != nullptr) calloc.free(l);
    }
  }

  void addFreqDict(String path) {
    final p = path.toNativeUtf8(allocator: calloc);
    try {
      _bindings!.addFreqDict(_handle!, p);
    } finally {
      calloc.free(p);
    }
  }

  void addPitchDict(String path) {
    final p = path.toNativeUtf8(allocator: calloc);
    try {
      _bindings!.addPitchDict(_handle!, p);
    } finally {
      calloc.free(p);
    }
  }

  void addKanjiDict(String path) {
    final p = path.toNativeUtf8(allocator: calloc);
    try {
      _bindings!.addKanjiDict(_handle!, p);
    } finally {
      calloc.free(p);
    }
  }

  void loadTransforms(String json) {
    final p = json.toNativeUtf8(allocator: calloc);
    try {
      _bindings!.loadTransforms(_handle!, p);
    } finally {
      calloc.free(p);
    }
  }

  // ── query ───────────────────────────────────────────────────────
  List<FushiTermResult> query(String expression) =>
      _queryWith(_bindings!.query, expression);

  /// 只要词频的 [query]：同一批 (expression, reading) 词条、同样的 rules 与
  /// frequencies，但 glossaries 与 pitches 恒为空——原生不富化音调、不解压释义。
  ///
  /// 给「拿一个词形去查它的词频」的调用方用（Anki 卡组按词频重排，几千张卡各查一次）。
  /// 释义解压加上把它拷过 FFI 是 [query] 的大头（真实词典集上平均每个词约 370 KB），
  /// 这些调用方一个字也不读；实测单次约 0.33 ms → 0.03 ms。
  List<FushiTermResult> queryFrequencies(String expression) =>
      _queryWith(_bindings!.queryFrequencies, expression);

  List<FushiTermResult> _queryWith(
    FfiQueryResult Function(Pointer<Void> handle, Pointer<Utf8> expression)
    nativeQuery,
    String expression,
  ) {
    final ep = expression.toNativeUtf8(allocator: calloc);
    try {
      final r = nativeQuery(_handle!, ep);
      final rPtr = calloc<FfiQueryResult>();
      rPtr.ref = r;
      try {
        final results = <FushiTermResult>[];
        for (int i = 0; i < r.count; i++) {
          results.add(_convertTerm(r.terms[i]));
        }
        return results;
      } finally {
        _bindings!.freeQueryResult(rPtr);
        calloc.free(rPtr);
      }
    } finally {
      calloc.free(ep);
    }
  }

  // ── kanji query ─────────────────────────────────────────────────
  List<FushiKanjiResult> queryKanji(String character) =>
      _queryKanjiWith(_bindings!, _handle!, character);

  /// 同步路径（[queryKanji]）与后台查词共用的一次原生汉字查询。
  static List<FushiKanjiResult> _queryKanjiWith(
    FushidictsFfiBindings bindings,
    Pointer<Void> handle,
    String character,
  ) {
    final cp = character.toNativeUtf8(allocator: calloc);
    try {
      final r = bindings.queryKanji(handle, cp);
      final rPtr = calloc<FfiKanjiResults>();
      rPtr.ref = r;
      try {
        final results = <FushiKanjiResult>[];
        for (int i = 0; i < r.count; i++) {
          results.add(_convertKanji(r.results[i]));
        }
        return results;
      } finally {
        bindings.freeKanjiResults(rPtr);
        calloc.free(rPtr);
      }
    } finally {
      calloc.free(cp);
    }
  }

  // ── lookup (with deinflection) ──────────────────────────────────
  //
  // 排序选项（上游 bc62d2b/86c6e2f）：默认参数下走老导出、行为零变化。
  // [frequencyDictionary]+[frequencyOrder] 指定按某 freq 词典升/降序（在
  // max_results 截断之前生效）；[primaryReading] 让 reading 精确匹配者排最前
  //（Yomitan 内链语义）。当前无设置 UI 消费方，管道先行。
  //
  // [chineseSimpToTrad]：这次查词按中文处理时置 true，引擎在原查询之外额外试另一种
  // 字形的拼写，**双向**：简体 → 繁體（OpenCC STCharacters 全部候选 + 台/港字形）让按
  // 繁體建索引的词典命中简体查询，繁體 → 简体（OpenCC TSCharacters）让按简体建索引的
  // 词典命中繁體查询；一字多候选全展开、由词典认真词，原形结果照常在、同长度时排在
  // 前面。引擎语言无关，由调用方判定（AppModel.lookupChineseSimpToTradFor）；默认
  // false，日语等其它语言的查询一字不变。参数名沿用历史的 SimpToTrad。
  //
  // [excludedDictionaries]：本次查词当作没装这些词典（按词典名精确匹配）。引擎在并入
  // 结果之前就摘掉它们的释义、频率与音调，所以不占 [maxResults] 名额、也不影响排序
  // （见 lookup.hpp 的 LookupOptions::excluded_dictionaries）。服务端常驻全部词典、按
  // 请求的启用集合查词用。默认空集 = 行为逐字不变。
  //
  // [scanLength]：null = 当前设置（[FushiDicts.scanLength]）。
  List<FushiLookupResult> lookup(
    String text, {
    int maxResults = FushiDicts.defaultMaxResults,
    int? scanLength,
    String? frequencyDictionary,
    FushiLookupFrequencyOrder frequencyOrder = FushiLookupFrequencyOrder.auto,
    String? primaryReading,
    bool chineseSimpToTrad = false,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
    Set<String> excludedDictionaries = const <String>{},
  }) => _lookupWith(
    _bindings!,
    _handle!,
    text,
    maxResults: maxResults,
    scanLength: scanLength ?? FushiDicts.scanLength,
    frequencyDictionary: frequencyDictionary,
    frequencyOrder: frequencyOrder,
    primaryReading: primaryReading,
    chineseSimpToTrad: chineseSimpToTrad,
    rubySpans: rubySpans,
    excludedDictionaries: excludedDictionaries,
  );

  /// 同步路径（[lookup]）与后台查词共用的一次原生 lookup（同一份封送与转换）。
  static List<FushiLookupResult> _lookupWith(
    FushidictsFfiBindings bindings,
    Pointer<Void> handle,
    String text, {
    required int scanLength,
    int maxResults = FushiDicts.defaultMaxResults,
    String? frequencyDictionary,
    FushiLookupFrequencyOrder frequencyOrder = FushiLookupFrequencyOrder.auto,
    String? primaryReading,
    bool chineseSimpToTrad = false,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
    Set<String> excludedDictionaries = const <String>{},
  }) {
    final bool useOptions =
        frequencyDictionary != null ||
        frequencyOrder != FushiLookupFrequencyOrder.auto ||
        primaryReading != null;
    // 原文振假名：UTF-16 区间换成引擎用的码点偏移，一次 FFI 整批带过去。
    final ({List<int> bounds, String readings}) ruby =
        rubySpansToCodePointBounds(text, rubySpans);
    final int rubyCount = ruby.bounds.length ~/ 2;
    final tp = text.toNativeUtf8(allocator: calloc);
    final fd = (frequencyDictionary ?? '').toNativeUtf8(allocator: calloc);
    final pr = (primaryReading ?? '').toNativeUtf8(allocator: calloc);
    final Pointer<Utf8> rr = rubyCount == 0
        ? nullptr
        : ruby.readings.toNativeUtf8(allocator: calloc);
    final Pointer<Int32> rb = rubyCount == 0
        ? nullptr
        : calloc<Int32>(ruby.bounds.length);
    if (rubyCount > 0) {
      rb.asTypedListOutOfLine(ruby.bounds.length).setAll(0, ruby.bounds);
    }
    final int flags = chineseSimpToTrad ? _lookupFlagChineseSimpToTrad : 0;
    // 排除词典：一次 FFI 整批带过去（NUL 结尾 UTF-8 串的指针数组）。空串跳过。
    final List<String> excluded = <String>[
      for (final String name in excludedDictionaries)
        if (name.isNotEmpty) name,
    ];
    final Pointer<Pointer<Utf8>> ex = excluded.isEmpty
        ? nullptr
        : calloc<Pointer<Utf8>>(excluded.length);
    for (int i = 0; i < excluded.length; i++) {
      ex[i] = excluded[i].toNativeUtf8(allocator: calloc);
    }
    try {
      final r = excluded.isNotEmpty
          ? bindings.lookupWithExclusions(
              handle,
              tp,
              maxResults,
              scanLength,
              fd,
              frequencyOrder.index,
              pr,
              flags,
              rb,
              rr,
              rubyCount,
              ex,
              excluded.length,
            )
          : rubyCount > 0
          ? bindings.lookupWithRuby(
              handle,
              tp,
              maxResults,
              scanLength,
              fd,
              frequencyOrder.index,
              pr,
              flags,
              rb,
              rr,
              rubyCount,
            )
          : chineseSimpToTrad
          ? bindings.lookupWithFlags(
              handle,
              tp,
              maxResults,
              scanLength,
              fd,
              frequencyOrder.index,
              pr,
              flags,
            )
          : useOptions
          ? bindings.lookupWithOptions(
              handle,
              tp,
              maxResults,
              scanLength,
              fd,
              frequencyOrder.index,
              pr,
            )
          : bindings.lookup(handle, tp, maxResults, scanLength);

      final rPtr = calloc<FfiLookupResults>();
      rPtr.ref = r;
      try {
        final results = <FushiLookupResult>[];
        for (int i = 0; i < r.count; i++) {
          final src = r.results[i];
          final trace = <FushiTransformGroup>[];
          for (int j = 0; j < src.traceCount; j++) {
            trace.add(
              FushiTransformGroup(
                name: _utf8OrEmpty(src.trace[j].name),
                description: _utf8OrEmpty(src.trace[j].description),
              ),
            );
          }
          results.add(
            FushiLookupResult(
              matched: _utf8OrEmpty(src.matched),
              deinflected: _utf8OrEmpty(src.deinflected),
              trace: trace,
              term: _convertTerm(src.term),
              preprocessorSteps: src.preprocessorSteps,
            ),
          );
        }
        return results;
      } finally {
        bindings.freeLookupResults(rPtr);
        calloc.free(rPtr);
      }
    } finally {
      calloc.free(tp);
      calloc.free(fd);
      calloc.free(pr);
      if (rubyCount > 0) {
        calloc.free(rr);
        calloc.free(rb);
      }
      if (excluded.isNotEmpty) {
        for (int i = 0; i < excluded.length; i++) {
          calloc.free(ex[i]);
        }
        calloc.free(ex);
      }
    }
  }

  // ── tokenize（最长匹配分词，一次 FFI 切完整段） ────────────────────
  //
  // 语义见 native tokenize.hpp：与此前 Dart 逐位置 `lookup(maxResults: 1)` 循环逐位
  // 一致——命中切首条结果的 matched 长度，未命中切一个 UTF-16 码元。返回每段的
  // UTF-16 码元数，总和 = [text].length。匹配长度缓存在原生句柄里，随词典集合重建
  // 而失效。

  /// 分词 + 可选的每段读音（每段再查一次 `lookup(段, 1)` 的首条读音，未命中为空串）。
  /// 原生调用失败时抛 [StateError]。[scanLength]：null = 当前 isolate 的设置。
  FushiTokenizedText tokenize(
    String text, {
    required bool withReadings,
    int? scanLength,
  }) => _tokenizeWith(
    _bindings!,
    _handle!,
    text,
    scanLength: scanLength ?? FushiDicts.scanLength,
    withReadings: withReadings,
  );

  /// [tokenize] 的一次原生分词：封送，再按「各段长度之和 = 原文长度」的闸门验收。
  static ({List<int> lengths, List<String> readings}) _tokenizeWith(
    FushidictsFfiBindings bindings,
    Pointer<Void> handle,
    String text, {
    required int scanLength,
    required bool withReadings,
  }) {
    // 带长传入（HBK-AUDIT-007）：`toNativeUtf8` 产出的是 C 串，原生按 NUL 定界会在
    // 正文里的 U+0000 处截断，切出来的总长对不上原文、整段被下面的闸门判失败。
    // `utf8.encode` 与 `toNativeUtf8` 同口径（孤立代理 → U+FFFD），只是不再靠 NUL。
    final Uint8List bytes = utf8.encode(text);
    // 至少分配 1 字节：空串也传一个有效指针，原生侧 nullptr 只表示非法调用。
    final Pointer<Uint8> tp = calloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
    try {
      tp.asTypedListOutOfLine(bytes.length).setAll(0, bytes);
      final r = bindings.tokenize(
        handle,
        tp,
        bytes.length,
        scanLength,
        withReadings ? 1 : 0,
      );
      final rPtr = calloc<FfiTokenizeResult>();
      rPtr.ref = r;
      try {
        final List<int> lengths = <int>[
          for (int i = 0; i < r.count; i++) r.lengths[i],
        ];
        int total = 0;
        for (final int l in lengths) {
          total += l;
        }
        // 原生闸门吞掉异常后返回 0 段：长度对不上原文就是这次原生分词失败。
        if (total != text.length) {
          throw StateError(
            'fushidicts tokenize returned $total code units for a '
            '${text.length}-unit text',
          );
        }
        final List<String> readings = <String>[
          if (withReadings && r.readings != nullptr)
            for (int i = 0; i < r.count; i++) _utf8OrEmpty(r.readings[i]),
        ];
        if (withReadings && readings.length != lengths.length) {
          throw StateError(
            'fushidicts tokenize returned ${readings.length} readings for '
            '${lengths.length} segments',
          );
        }
        return (lengths: lengths, readings: readings);
      } finally {
        bindings.freeTokenizeResult(rPtr);
        calloc.free(rPtr);
      }
    } finally {
      calloc.free(tp);
    }
  }

  /// [text] 开头的最长匹配长度（UTF-16 码元；0 = 未命中）。
  ///
  /// 引擎只看前 [scanLength] + 1 个码点（见 tokenize.hpp），这里先按码点截好
  /// 再编码——调用方传进来的可能是整段余文，没必要整段转 UTF-8。
  int matchedLength(String text, {int? scanLength}) {
    final int window = scanLength ?? FushiDicts.scanLength;
    final tp = FushiDicts.scanWindowOf(
      text,
      scanLength: window,
    ).toNativeUtf8(allocator: calloc);
    try {
      return _bindings!.matchLength(_handle!, tp, window);
    } finally {
      calloc.free(tp);
    }
  }

  // ── styles ──────────────────────────────────────────────────────
  List<FushiDictStyle> getStyles() {
    final r = _bindings!.getStyles(_handle!);
    final rPtr = calloc<FfiDictStyles>();
    rPtr.ref = r;
    try {
      final styles = <FushiDictStyle>[];
      for (int i = 0; i < r.count; i++) {
        styles.add(
          FushiDictStyle(
            dictName: _utf8OrEmpty(r.items[i].dictName),
            styles: _utf8OrEmpty(r.items[i].styles),
          ),
        );
      }
      return styles;
    } finally {
      _bindings!.freeStyles(rPtr);
      calloc.free(rPtr);
    }
  }

  // ── media ───────────────────────────────────────────────────────
  Uint8List? getMediaFile(String dictName, String mediaPath) {
    final dn = dictName.toNativeUtf8(allocator: calloc);
    final mp = mediaPath.toNativeUtf8(allocator: calloc);
    try {
      final r = _bindings!.getMedia(_handle!, dn, mp);
      final rPtr = calloc<FfiMediaFile>();
      rPtr.ref = r;
      try {
        Uint8List? bytes;
        if (r.size > 0 && r.data != nullptr) {
          bytes = Uint8List.fromList(r.data.asTypedListOutOfLine(r.size));
        } else if (r.size > 0 && r.data == nullptr) {
          // HBK-AUDIT-100: native kept the real size but data is NULL — this is
          // an allocation failure (malloc returned NULL for a large media
          // file), NOT a genuine miss (which reports size == 0). Surface a
          // diagnostic so OOM is distinguishable from not-found instead of
          // collapsing both into the same silent null. The contract stays
          // `Uint8List?` so the unguarded WebView callers keep degrading to a
          // 404 rather than crashing; the true fix (size=0 / error flag on
          // alloc failure) belongs in fushidicts_ffi.cpp.
          fushiDebugPrint(
            '[fushidicts] getMediaFile: native allocation failed for '
            '"$dictName/$mediaPath" (size=${r.size}, data=null); reporting '
            'as not-found.',
          );
        }
        return bytes;
      } finally {
        _bindings!.freeMedia(rPtr);
        calloc.free(rPtr);
      }
    } finally {
      calloc.free(dn);
      calloc.free(mp);
    }
  }
}

/// [FushiDicts.ensureRedirectFlags] 的后台 isolate debugName。
const String kRedirectFlagIsolateName = 'fushi-dict-redirect-flag';

/// [FushiDicts.ensureRedirectFlags] 的结果。
class FushiRedirectFlagReport {
  const FushiRedirectFlagReport({
    required this.results,
    required this.deferred,
  });

  /// 目录 → 原生返回值（1 含纯重定向 / 0 不含 / -1 读不了）。
  final Map<String, int> results;

  /// 因进入「映射保持释放」作用域（删 / 覆盖词典）而本轮没做的目录。
  final List<String> deferred;

  /// 读不了的目录（-1）。
  List<String> get unreadable => <String>[
    for (final MapEntry<String, int> e in results.entries)
      if (e.value < 0) e.key,
  ];
}

/// 词典目录里的竖排标记文件，存在即是（原生 `headword_browser.hpp` 的 `kVerticalFlagFile`）。
const String kVerticalTextFlagFile = 'vertical_text.flag';

/// [FushiDicts.ensureHeadwordIndexes] 的后台 isolate debugName。
const String kHeadwordIndexIsolateName = 'fushi-dict-headword-index';

/// [FushiDicts.ensureInlinedStylesheetMarkers] 的后台 isolate debugName。
const String kInlinedStylesheetsIsolateName = 'fushi-dict-inlined-stylesheets';

/// 单本 styles.css「已内联样式表」标记补写的结果（原生
/// `ensure_inlined_stylesheets_marker` 的返回值）。
enum InlinedStylesheetsOutcome {
  /// -1：读不了 / 写不了；styles.css 原样，下次再试。
  failed(-1),

  /// 0：无需处理（没有 styles.css，或第一行已是标记）。
  upToDate(0),

  /// 1：这次补写了标记（下一次装载生效）。
  written(1),

  /// 2：不是简单词典（MDX / StarDict / DSL 以外），不动。
  notApplicable(2);

  const InlinedStylesheetsOutcome(this.code);

  final int code;

  static InlinedStylesheetsOutcome fromCode(int code) {
    for (final InlinedStylesheetsOutcome o in values) {
      if (o.code == code) return o;
    }
    return failed;
  }
}

/// [FushiDicts.ensureInlinedStylesheetMarkers] 的结果。
class InlinedStylesheetsReport {
  const InlinedStylesheetsReport({
    required this.results,
    required this.deferred,
  });

  /// 目录 → 结果（开始前目录已不存在而跳过的不在里面）。
  final Map<String, InlinedStylesheetsOutcome> results;

  /// 因进入「映射保持释放」作用域（删 / 覆盖词典）而本轮没做的目录。
  final List<String> deferred;

  List<String> _where(InlinedStylesheetsOutcome outcome) => <String>[
    for (final MapEntry<String, InlinedStylesheetsOutcome> e in results.entries)
      if (e.value == outcome) e.key,
  ];

  List<String> get written => _where(InlinedStylesheetsOutcome.written);
  List<String> get failed => _where(InlinedStylesheetsOutcome.failed);
}

/// [FushiDicts.upgradeDictionaryFormats] 的后台 isolate debugName。
const String kDictUpgradeIsolateName = 'fushi-dict-format-upgrade';

/// [FushiDicts.probeDictContent] / [FushiDicts.probeDictMetaType] 的后台 isolate debugName。
const String kDictProbeIsolateName = 'fushi-dict-type-probe';

/// 单本词典原地升级 / 检查的结果（原生 `fushidicts::UpgradeResult` 的五个值）。
enum FushiDictUpgradeOutcome {
  /// -1：读不了 / 写不了；词典原样可用（旧格式照常查词），下次再试。
  failed(-1),

  /// 0：已是最新（顺带清理了遗留的旧文件）。
  upToDate(0),

  /// 1：本次写出了新格式；下一次装载生效。
  upgraded(1),

  /// 2：新格式装不下这本词典，保持旧式、照常可用。
  notApplicable(2),

  /// 3：只检查（[FushiDicts.tidyDictionaryFormats]）时：旧式词典待升级，本次什么都没写。
  pending(3);

  const FushiDictUpgradeOutcome(this.code);

  /// 原生返回码。
  final int code;

  /// 原生返回码 → 枚举；不认识的码按 [failed] 处理（词典照样按旧格式可用）。
  static FushiDictUpgradeOutcome fromCode(int code) {
    for (final FushiDictUpgradeOutcome o in values) {
      if (o.code == code) return o;
    }
    return failed;
  }
}

/// [FushiDicts.upgradeDictionaryFormats] 的逐本进度回调。
typedef FushiDictUpgradeProgress =
    void Function(
      int done,
      int total,
      String dictDir,
      FushiDictUpgradeOutcome outcome,
    );

/// [FushiDicts.upgradeDictionaryFormats] 的结果。
class FushiDictUpgradeReport {
  const FushiDictUpgradeReport({required this.results, required this.deferred});

  /// 目录 → 结果（不存在而跳过的目录不在里面）。
  final Map<String, FushiDictUpgradeOutcome> results;

  /// 因进入「映射保持释放」作用域（删 / 覆盖词典）而本轮没做的目录。
  final List<String> deferred;

  List<String> _where(FushiDictUpgradeOutcome outcome) => <String>[
    for (final MapEntry<String, FushiDictUpgradeOutcome> e in results.entries)
      if (e.value == outcome) e.key,
  ];

  /// 本轮升级过的目录（要重载引擎才用得上新格式）。
  List<String> get upgraded => _where(FushiDictUpgradeOutcome.upgraded);

  /// 已是最新的目录。
  List<String> get upToDate => _where(FushiDictUpgradeOutcome.upToDate);

  /// 升级失败的目录（词典原样可用）。
  List<String> get failed => _where(FushiDictUpgradeOutcome.failed);

  /// 不适用、保持旧式的目录。
  List<String> get notApplicable =>
      _where(FushiDictUpgradeOutcome.notApplicable);

  /// 待升级（只检查时报的）目录。
  List<String> get pending => _where(FushiDictUpgradeOutcome.pending);

  /// 是否有任何一本升级过。
  bool get anyUpgraded =>
      results.values.contains(FushiDictUpgradeOutcome.upgraded);
}
