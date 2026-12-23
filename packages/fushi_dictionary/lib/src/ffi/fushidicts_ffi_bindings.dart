import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:fushi_ffi_view/native_library.dart';

export 'package:fushi_ffi_view/native_library.dart'
    show NativeLibraryUnavailableError;

/// 环境变量：显式指定 fushidicts 原生库的绝对路径（测试 / CI / 手工部署）。登记表
/// `native/crates.json` 里 fushidicts 的 `env_prefix`（`FUSHI_DICTS`）加 `_LIB`：CI 的
/// `.github/actions/host-test-libs` 用它把测试指向按登记表编出的那份库。
const String kFushiDictsLibEnv = 'FUSHI_DICTS_LIB';

/// fushidicts 原生库（C++ 模块）的 spec（登记表 `native/crates.json`；加载规则见
/// [NativeLibraryLoader]）。硬依赖：加载失败抛 [NativeLibraryUnavailableError]。iOS 由 Xcode 工程
/// 静态链进主二进制。
const NativeLibrarySpec kFushiDictsSpec = NativeLibrarySpec(
  name: 'fushidicts',
  envVar: kFushiDictsLibEnv,
  windows: 'fushidicts_ffi.dll',
  macos: 'libfushidicts_ffi.dylib',
  linux: 'libfushidicts_ffi.so',
  android: 'libfushidicts_ffi.so',
  check: _checkBindings,
  buildHint:
      'build it with native/fushidicts/build_*.{ps1,sh} (tool/native_libs.ps1 / tool/bootstrap.sh run them)',
);

/// 核心符号表能整份构造（C++ 模块没有 ABI 握手；缺符号抛 [ArgumentError]，加载器记成这个候选的失败
/// 原因、统一转成 [NativeLibraryUnavailableError]）。
String? _checkBindings(DynamicLibrary lib) {
  FushidictsFfiBindings._of(lib);
  return null;
}

/// 打开 fushidicts 原生库：[FushidictsFfiBindings.libraryPathOverride] 点名了文件就只认它，否则按
/// [NativeLibraryLoader] 的默认候选（本 isolate 缓存）。打不开一律抛 [NativeLibraryUnavailableError]：
/// 下面几个「按需解析」的可选导出只把**这份库没有那个符号**当成 null（`providesSymbol` 探），库本身
/// 加载不了不是「不支持」，不并进去。
DynamicLibrary _openNativeLib() {
  final String? override = FushidictsFfiBindings.libraryPathOverride;
  return (override != null && override.isNotEmpty
          ? NativeLibraryLoader.load(kFushiDictsSpec, libraryPath: override)
          : NativeLibraryLoader.instance(kFushiDictsSpec))
      .library;
}

// ── C struct mirrors ────────────────────────────────────────────────

final class FfiGlossary extends Struct {
  external Pointer<Utf8> dictName;
  external Pointer<Utf8> glossary;
  external Pointer<Utf8> definitionTags;
  external Pointer<Utf8> termTags;
}

final class FfiFrequency extends Struct {
  external Pointer<Utf8> dictName;
  external Pointer<Int32> values;
  external Pointer<Pointer<Utf8>> displayValues;
  @Int32()
  external int count;
}

final class FfiPitch extends Struct {
  external Pointer<Utf8> dictName;
  external Pointer<Int32> positions;
  @Int32()
  external int count;
  external Pointer<Pointer<Utf8>> transcriptions;
  @Int32()
  external int transcriptionCount;
  // 79c55c2 二期：pattern 式 accent（"heiban" 等字符串位）；与 native FfiPitch
  // 字段顺序严格镜像。
  external Pointer<Pointer<Utf8>> patterns;
  @Int32()
  external int patternCount;
}

final class FfiTermResult extends Struct {
  external Pointer<Utf8> expression;
  external Pointer<Utf8> reading;
  external Pointer<Utf8> rules;
  external Pointer<FfiGlossary> glossaries;
  @Int32()
  external int glossaryCount;
  external Pointer<FfiFrequency> frequencies;
  @Int32()
  external int frequencyCount;
  external Pointer<FfiPitch> pitches;
  @Int32()
  external int pitchCount;
}

final class FfiQueryResult extends Struct {
  external Pointer<FfiTermResult> terms;
  @Int32()
  external int count;
}

final class FfiTransformGroup extends Struct {
  external Pointer<Utf8> name;
  external Pointer<Utf8> description;
}

final class FfiLookupResult extends Struct {
  external Pointer<Utf8> matched;
  external Pointer<Utf8> deinflected;
  external Pointer<FfiTransformGroup> trace;
  @Int32()
  external int traceCount;
  external FfiTermResult term;
  @Int32()
  external int preprocessorSteps;
}

final class FfiLookupResults extends Struct {
  external Pointer<FfiLookupResult> results;
  @Int32()
  external int count;
}

/// `fushidicts_tokenize` 的返回：每段的 UTF-16 码元数（+ 可选的每段读音）。
final class FfiTokenizeResult extends Struct {
  external Pointer<Int32> lengths;
  external Pointer<Pointer<Utf8>> readings;
  @Int32()
  external int count;
}

final class FfiImportResult extends Struct {
  @Int32()
  external int success;
  external Pointer<Utf8> title;
  @Int32()
  external int termCount;
  @Int32()
  external int metaCount;
  @Int32()
  external int freqCount;
  @Int32()
  external int pitchCount;
  @Int32()
  external int mediaCount;
  @Int32()
  external int kanjiCount;
  external Pointer<Utf8> detectedType;
  external Pointer<Utf8> error;
}

final class FfiDictStyle extends Struct {
  external Pointer<Utf8> dictName;
  external Pointer<Utf8> styles;
}

final class FfiDictStyles extends Struct {
  external Pointer<FfiDictStyle> items;
  @Int32()
  external int count;
}

final class FfiMediaFile extends Struct {
  external Pointer<Uint8> data;
  @Int32()
  external int size;
}

final class FfiKanjiResult extends Struct {
  external Pointer<Utf8> character;
  external Pointer<Utf8> onyomi;
  external Pointer<Utf8> kunyomi;
  external Pointer<Utf8> radical;
  @Int32()
  external int strokes;
  external Pointer<Pointer<Utf8>> meanings;
  @Int32()
  external int meaningCount;
  // v2 词典的完整 stats 键值对（JLPT/grade 等）；与 native FfiKanjiResult 字段
  // 顺序严格镜像（stat_keys/stat_values 平行数组，长度 statCount）。
  external Pointer<Pointer<Utf8>> statKeys;
  external Pointer<Pointer<Utf8>> statValues;
  @Int32()
  external int statCount;
  external Pointer<Utf8> dictName;
}

final class FfiKanjiResults extends Struct {
  external Pointer<FfiKanjiResult> results;
  @Int32()
  external int count;
}

// ── native function typedefs ────────────────────────────────────────

typedef _ImportDart =
    FfiImportResult Function(
      Pointer<Utf8> zipPath,
      Pointer<Utf8> outputDir,
      Pointer<Utf8> breadcrumbDir,
    );

typedef _ProbeDictContentNative = Int32 Function(Pointer<Utf8> dir);
typedef _ProbeDictContentDart = int Function(Pointer<Utf8> dir);

typedef _FreeImportResultDart = void Function(Pointer<FfiImportResult> r);

typedef _CreateDart = Pointer<Void> Function();

typedef _DestroyDart = void Function(Pointer<Void> handle);

typedef _AddDictNative =
    Void Function(Pointer<Void> handle, Pointer<Utf8> path);
typedef _AddDictDart = void Function(Pointer<Void> handle, Pointer<Utf8> path);
typedef _AddTermDictWithLanguageNative =
    Void Function(
      Pointer<Void> handle,
      Pointer<Utf8> path,
      Pointer<Utf8> language,
    );
typedef _AddTermDictWithLanguageDart =
    void Function(
      Pointer<Void> handle,
      Pointer<Utf8> path,
      Pointer<Utf8> language,
    );

typedef _PrepareUnionFilterNative =
    Void Function(Pointer<Void> handle, Pointer<Utf8> cacheDir, Int32 wait);
typedef _PrepareUnionFilterDart =
    void Function(Pointer<Void> handle, Pointer<Utf8> cacheDir, int wait);
typedef _UnionFilterStateDart = int Function(Pointer<Void> handle);

typedef _LoadTransformsDart =
    void Function(Pointer<Void> handle, Pointer<Utf8> json);

typedef _QueryDart =
    FfiQueryResult Function(Pointer<Void> handle, Pointer<Utf8> expression);

typedef _FreeQueryResultDart = void Function(Pointer<FfiQueryResult> r);

typedef _LookupDart =
    FfiLookupResults Function(
      Pointer<Void> handle,
      Pointer<Utf8> text,
      int maxResults,
      int scanLength,
    );

typedef _LookupWithOptionsDart =
    FfiLookupResults Function(
      Pointer<Void> handle,
      Pointer<Utf8> text,
      int maxResults,
      int scanLength,
      Pointer<Utf8> freqDict,
      int freqOrder,
      Pointer<Utf8> primaryReading,
    );

// 带 flags 的 lookup（bit0 = 中文简→繁回落）；老导出签名不动。
typedef _LookupWithFlagsDart =
    FfiLookupResults Function(
      Pointer<Void> handle,
      Pointer<Utf8> text,
      int maxResults,
      int scanLength,
      Pointer<Utf8> freqDict,
      int freqOrder,
      Pointer<Utf8> primaryReading,
      int flags,
    );

// 带原文振假名的 lookup：rubyBounds = 2*rubyCount 个查询串码点偏移（start, end 交替），
// rubyReadings = rubyCount 个 <rt> 读音以 U+001F 连接。
typedef _LookupWithRubyDart =
    FfiLookupResults Function(
      Pointer<Void> handle,
      Pointer<Utf8> text,
      int maxResults,
      int scanLength,
      Pointer<Utf8> freqDict,
      int freqOrder,
      Pointer<Utf8> primaryReading,
      int flags,
      Pointer<Int32> rubyBounds,
      Pointer<Utf8> rubyReadings,
      int rubyCount,
    );

// 带排除词典的 lookup（其余参数同 [_LookupWithRubyDart]，无 ruby 时传 nullptr / 0）：
// excludedNames = excludedCount 个 NUL 结尾 UTF-8 词典名的指针数组。
typedef _LookupWithExclusionsDart =
    FfiLookupResults Function(
      Pointer<Void> handle,
      Pointer<Utf8> text,
      int maxResults,
      int scanLength,
      Pointer<Utf8> freqDict,
      int freqOrder,
      Pointer<Utf8> primaryReading,
      int flags,
      Pointer<Int32> rubyBounds,
      Pointer<Utf8> rubyReadings,
      int rubyCount,
      Pointer<Pointer<Utf8>> excludedNames,
      int excludedCount,
    );

typedef _FreeLookupResultsDart = void Function(Pointer<FfiLookupResults> r);

typedef _GetStylesDart = FfiDictStyles Function(Pointer<Void> handle);

typedef _FreeStylesDart = void Function(Pointer<FfiDictStyles> r);

typedef _GetMediaDart =
    FfiMediaFile Function(
      Pointer<Void> handle,
      Pointer<Utf8> dictName,
      Pointer<Utf8> mediaPath,
    );

typedef _FreeMediaDart = void Function(Pointer<FfiMediaFile> r);

typedef _QueryKanjiDart =
    FfiKanjiResults Function(Pointer<Void> handle, Pointer<Utf8> character);

typedef _FreeKanjiResultsDart = void Function(Pointer<FfiKanjiResults> r);

typedef _FreeStringDart = void Function(Pointer<Utf8> s);

// [text] 是带长 UTF-8 缓冲（[textBytes] 字节，不靠结尾 NUL 定界）：Dart 字符串里
// 合法的 U+0000 是正文的一部分（HBK-AUDIT-007）。
typedef _TokenizeNative =
    FfiTokenizeResult Function(
      Pointer<Void> handle,
      Pointer<Uint8> text,
      Int32 textBytes,
      Int32 scanLength,
      Int32 withReadings,
    );
typedef _TokenizeDart =
    FfiTokenizeResult Function(
      Pointer<Void> handle,
      Pointer<Uint8> text,
      int textBytes,
      int scanLength,
      int withReadings,
    );

typedef _FreeTokenizeResultDart = void Function(Pointer<FfiTokenizeResult> r);

typedef _MatchLengthNative =
    Int32 Function(Pointer<Void> handle, Pointer<Utf8> text, Int32 scanLength);
typedef _MatchLengthDart =
    int Function(Pointer<Void> handle, Pointer<Utf8> text, int scanLength);

typedef _RetainDart = int Function(Pointer<Void> handle);

// ── bindings class ──────────────────────────────────────────────────

class FushidictsFfiBindings {
  /// 原生库的绝对路径覆盖（null = 各平台默认的裸名 / exe 旁 `lib/` 搜索）。
  ///
  /// isolate 局部：后台 isolate（`FushiDicts.importDictionary`）由调用方带过去。
  /// 必须在首次创建绑定（首个 `FushiDicts` 实例 / 导入 / 探测）之前设好——绑定
  /// 一旦创建就缓存，之后改它不会换库。
  static String? libraryPathOverride;

  /// 打开库并解析全部核心符号；库加载不了、或缺核心符号（库比绑定旧，加载时 [kFushiDictsSpec] 的
  /// `check` 就判掉了）都抛 [NativeLibraryUnavailableError]。
  FushidictsFfiBindings() : this._of(_openNativeLib());

  FushidictsFfiBindings._of(DynamicLibrary lib) {
    _lib = lib;
    _bindSymbols();
  }

  void _bindSymbols() {
    import_ = _lib
        .lookupFunction<
          FfiImportResult Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>),
          _ImportDart
        >('fushidicts_import');
    probeDictContent = _lib
        .lookupFunction<_ProbeDictContentNative, _ProbeDictContentDart>(
          'fushidicts_probe_dict_content',
        );
    freeImportResult = _lib
        .lookupFunction<
          Void Function(Pointer<FfiImportResult>),
          _FreeImportResultDart
        >('fushidicts_free_import_result');
    create = _lib.lookupFunction<Pointer<Void> Function(), _CreateDart>(
      'fushidicts_create',
    );
    destroy = _lib.lookupFunction<Void Function(Pointer<Void>), _DestroyDart>(
      'fushidicts_destroy',
    );
    retain = _lib.lookupFunction<Int32 Function(Pointer<Void>), _RetainDart>(
      'fushidicts_retain',
    );
    release = _lib.lookupFunction<Void Function(Pointer<Void>), _DestroyDart>(
      'fushidicts_release',
    );
    addTermDict = _lib.lookupFunction<_AddDictNative, _AddDictDart>(
      'fushidicts_add_term_dict',
    );
    addTermDictWithLanguage = _lib
        .lookupFunction<
          _AddTermDictWithLanguageNative,
          _AddTermDictWithLanguageDart
        >('fushidicts_add_term_dict_with_language');
    addFreqDict = _lib.lookupFunction<_AddDictNative, _AddDictDart>(
      'fushidicts_add_freq_dict',
    );
    addPitchDict = _lib.lookupFunction<_AddDictNative, _AddDictDart>(
      'fushidicts_add_pitch_dict',
    );
    addKanjiDict = _lib.lookupFunction<_AddDictNative, _AddDictDart>(
      'fushidicts_add_kanji_dict',
    );
    prepareUnionFilter = _lib
        .lookupFunction<_PrepareUnionFilterNative, _PrepareUnionFilterDart>(
          'fushidicts_prepare_union_filter',
        );
    unionFilterState = _lib
        .lookupFunction<Int32 Function(Pointer<Void>), _UnionFilterStateDart>(
          'fushidicts_union_filter_state',
        );
    loadTransforms = _lib
        .lookupFunction<
          Void Function(Pointer<Void>, Pointer<Utf8>),
          _LoadTransformsDart
        >('fushidicts_load_transforms');
    query = _lib
        .lookupFunction<
          FfiQueryResult Function(Pointer<Void>, Pointer<Utf8>),
          _QueryDart
        >('fushidicts_query');
    queryFrequencies = _lib
        .lookupFunction<
          FfiQueryResult Function(Pointer<Void>, Pointer<Utf8>),
          _QueryDart
        >('fushidicts_query_frequencies');
    freeQueryResult = _lib
        .lookupFunction<
          Void Function(Pointer<FfiQueryResult>),
          _FreeQueryResultDart
        >('fushidicts_free_query_result');
    lookup = _lib
        .lookupFunction<
          FfiLookupResults Function(Pointer<Void>, Pointer<Utf8>, Int32, Int32),
          _LookupDart
        >('fushidicts_lookup');
    lookupWithOptions = _lib
        .lookupFunction<
          FfiLookupResults Function(
            Pointer<Void>,
            Pointer<Utf8>,
            Int32,
            Int32,
            Pointer<Utf8>,
            Int32,
            Pointer<Utf8>,
          ),
          _LookupWithOptionsDart
        >('fushidicts_lookup_with_options');
    lookupWithFlags = _lib
        .lookupFunction<
          FfiLookupResults Function(
            Pointer<Void>,
            Pointer<Utf8>,
            Int32,
            Int32,
            Pointer<Utf8>,
            Int32,
            Pointer<Utf8>,
            Int32,
          ),
          _LookupWithFlagsDart
        >('fushidicts_lookup_with_flags');
    lookupWithRuby = _lib
        .lookupFunction<
          FfiLookupResults Function(
            Pointer<Void>,
            Pointer<Utf8>,
            Int32,
            Int32,
            Pointer<Utf8>,
            Int32,
            Pointer<Utf8>,
            Int32,
            Pointer<Int32>,
            Pointer<Utf8>,
            Int32,
          ),
          _LookupWithRubyDart
        >('fushidicts_lookup_with_ruby');
    lookupWithExclusions = _lib
        .lookupFunction<
          FfiLookupResults Function(
            Pointer<Void>,
            Pointer<Utf8>,
            Int32,
            Int32,
            Pointer<Utf8>,
            Int32,
            Pointer<Utf8>,
            Int32,
            Pointer<Int32>,
            Pointer<Utf8>,
            Int32,
            Pointer<Pointer<Utf8>>,
            Int32,
          ),
          _LookupWithExclusionsDart
        >('fushidicts_lookup_with_exclusions');
    freeLookupResults = _lib
        .lookupFunction<
          Void Function(Pointer<FfiLookupResults>),
          _FreeLookupResultsDart
        >('fushidicts_free_lookup_results');
    getStyles = _lib
        .lookupFunction<FfiDictStyles Function(Pointer<Void>), _GetStylesDart>(
          'fushidicts_get_styles',
        );
    freeStyles = _lib
        .lookupFunction<Void Function(Pointer<FfiDictStyles>), _FreeStylesDart>(
          'fushidicts_free_styles',
        );
    getMedia = _lib
        .lookupFunction<
          FfiMediaFile Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>),
          _GetMediaDart
        >('fushidicts_get_media');
    freeMedia = _lib
        .lookupFunction<Void Function(Pointer<FfiMediaFile>), _FreeMediaDart>(
          'fushidicts_free_media',
        );
    queryKanji = _lib
        .lookupFunction<
          FfiKanjiResults Function(Pointer<Void>, Pointer<Utf8>),
          _QueryKanjiDart
        >('fushidicts_query_kanji');
    freeKanjiResults = _lib
        .lookupFunction<
          Void Function(Pointer<FfiKanjiResults>),
          _FreeKanjiResultsDart
        >('fushidicts_free_kanji_results');
    freeString = _lib
        .lookupFunction<Void Function(Pointer<Utf8>), _FreeStringDart>(
          'fushidicts_free_string',
        );
    tokenize = _lib.lookupFunction<_TokenizeNative, _TokenizeDart>(
      'fushidicts_tokenize',
    );
    freeTokenizeResult = _lib
        .lookupFunction<
          Void Function(Pointer<FfiTokenizeResult>),
          _FreeTokenizeResultDart
        >('fushidicts_free_tokenize_result');
    matchLength = _lib.lookupFunction<_MatchLengthNative, _MatchLengthDart>(
      'fushidicts_match_length',
    );
  }

  late final DynamicLibrary _lib;

  late final _ImportDart import_;
  late final _ProbeDictContentDart probeDictContent;
  late final _FreeImportResultDart freeImportResult;
  late final _CreateDart create;

  /// `fushidicts_destroy` 是**退役**：还掉宿主的引用，在飞借用（[retain]）都还完才销毁。
  late final _DestroyDart destroy;

  /// 借一个句柄引用（1 = 借到，0 = 已退役）。调用方必须自己仍持有一个引用。
  late final _RetainDart retain;

  /// 还一个 [retain] 借来的引用；最后一个归还时销毁句柄（解除文件映射）。
  late final _DestroyDart release;
  late final _AddDictDart addTermDict;

  /// 同 [addTermDict]，另带这本词典词头的语言（BCP-47）。标了语言的词典只接受本语言
  /// 变形表还原出来的词形，见 native `DictionaryQuery::add_term_dict`。
  late final _AddTermDictWithLanguageDart addTermDictWithLanguage;
  late final _AddDictDart addFreqDict;
  late final _AddDictDart addPitchDict;
  late final _AddDictDart addKanjiDict;

  /// 准备联合过滤器（跨词典的键过滤器，纯加速、不改结果）。`cacheDir` 空串 = 只在
  /// 内存里建；`wait` 0 = 立刻返回、引擎在自己的后台线程里建。
  late final _PrepareUnionFilterDart prepareUnionFilter;

  /// 联合过滤器状态：0 没有 / 1 后台构建中 / 2 已就绪。
  late final _UnionFilterStateDart unionFilterState;
  late final _LoadTransformsDart loadTransforms;
  late final _QueryDart query;

  /// 只要词频的 [query]：词条的 glossary / pitch 恒为空（原生不富化音调、不解压释义）。
  /// 结果同样用 [freeQueryResult] 释放。
  late final _QueryDart queryFrequencies;
  late final _FreeQueryResultDart freeQueryResult;
  late final _LookupDart lookup;
  late final _LookupWithOptionsDart lookupWithOptions;
  late final _LookupWithFlagsDart lookupWithFlags;
  late final _LookupWithRubyDart lookupWithRuby;
  late final _LookupWithExclusionsDart lookupWithExclusions;
  late final _FreeLookupResultsDart freeLookupResults;
  late final _GetStylesDart getStyles;
  late final _FreeStylesDart freeStyles;
  late final _GetMediaDart getMedia;
  late final _FreeMediaDart freeMedia;
  late final _QueryKanjiDart queryKanji;
  late final _FreeKanjiResultsDart freeKanjiResults;
  late final _FreeStringDart freeString;
  late final _TokenizeDart tokenize;
  late final _FreeTokenizeResultDart freeTokenizeResult;
  late final _MatchLengthDart matchLength;
}

// ── 已导入词典的 redirect_glossary.flag 迁移（按需解析） ──────────────

typedef _EnsureRedirectFlagNative = Int32 Function(Pointer<Utf8> dir);
typedef EnsureRedirectFlagDart = int Function(Pointer<Utf8> dir);

/// `fushidicts_ensure_redirect_flag` 的绑定，**用到时才解析**（理由同
/// [lookupZstdDecompressFile]：这是一次性迁移，随包旧库缺这个导出时只让迁移报
/// 「不支持」，不能连累整套查词绑定在构造时抛）。
///
/// 原生语义（`query.cpp` 的 `ensure_redirect_glossary_flag`）：已有与当前 blobs.bin
/// 大小一致的标记文件就直接读它返回；否则整本扫描（单本最多约 1 s）并写回标记。
/// 返回 1 = 含纯重定向 glossary，0 = 不含，-1 = 读不了。不需要查询句柄。
EnsureRedirectFlagDart? lookupEnsureRedirectFlag() {
  final DynamicLibrary lib = _openNativeLib();
  if (!lib.providesSymbol('fushidicts_ensure_redirect_flag')) return null;
  return lib.lookupFunction<_EnsureRedirectFlagNative, EnsureRedirectFlagDart>(
    'fushidicts_ensure_redirect_flag',
  );
}

// ── 存量词典原地升级（按需解析） ───────────────────────────────────

typedef _UpgradeDictionaryNative =
    Int32 Function(Pointer<Utf8> dictDir, Int32 allowMetaRewrite);
typedef UpgradeDictionaryDart =
    int Function(Pointer<Utf8> dictDir, int allowMetaRewrite);

/// `fushidicts_upgrade_dictionary` 的绑定，**用到时才解析**（理由同
/// [lookupEnsureRedirectFlag]：一次性迁移，随包旧库缺这个导出时只让升级报「不支持」，
/// 不能连累整套查词绑定在构造时抛）。
///
/// 原生语义（`fushidicts/upgrade.hpp`）：把旧式索引换成新索引、纯 freq / pitch / ipa
/// 词典（`allowMetaRewrite` 非 0 时）顺带预解析记录。只创建新文件再改名提交，引擎正
/// 装着这本词典时也能调；新索引在下一次装载时生效。返回 0 已是最新（顺带清理遗留
/// 旧文件）/ 1 已升级 / 2 不适用（保持旧式、照常可用）/ -1 失败（词典原样可用）。
/// 不需要查询句柄；大词典单本可达秒级，必须放后台 isolate。
UpgradeDictionaryDart? lookupUpgradeDictionary() {
  final DynamicLibrary lib = _openNativeLib();
  if (!lib.providesSymbol('fushidicts_upgrade_dictionary')) return null;
  return lib.lookupFunction<_UpgradeDictionaryNative, UpgradeDictionaryDart>(
    'fushidicts_upgrade_dictionary',
  );
}

typedef _TidyDictionaryNative = Int32 Function(Pointer<Utf8> dictDir);
typedef TidyDictionaryDart = int Function(Pointer<Utf8> dictDir);

/// `fushidicts_tidy_dictionary` 的绑定，用到时才解析（理由同
/// [lookupUpgradeDictionary]）。
///
/// 原生语义（`fushidicts/upgrade.hpp` 的 `convert = false`）：只检查 + 清理。已是新索引
/// 的词典顺带清掉遗留旧文件、把完成标记换成 `.fushidicts_3`，返回 0；旧式词典**不改写**，
/// 返回 3（待升级）；装不进新索引的返回 2；读不了返回 -1。宿主每次启动静默调用，有待
/// 升级的先征得用户同意再调 [lookupUpgradeDictionary]。会碰磁盘，放后台 isolate。
TidyDictionaryDart? lookupTidyDictionary() {
  final DynamicLibrary lib = _openNativeLib();
  if (!lib.providesSymbol('fushidicts_tidy_dictionary')) return null;
  return lib.lookupFunction<_TidyDictionaryNative, TidyDictionaryDart>(
    'fushidicts_tidy_dictionary',
  );
}

// ── zstd 文件解压（按需解析） ───────────────────────────────────────

typedef _ZstdDecompressFileNative =
    Int32 Function(Pointer<Utf8> inPath, Pointer<Utf8> outPath);
typedef ZstdDecompressFileDart =
    int Function(Pointer<Utf8> inPath, Pointer<Utf8> outPath);

/// `fushidicts_zstd_decompress_file` 的绑定，**用到时才解析**。
///
/// 不放进 [FushidictsFfiBindings] 的构造函数：那里是急切查找，某个平台上随包
/// 的原生库若还是没有这个导出的旧版本，整套查词绑定会在构造时一起抛。单独解析
/// 让缺符号只影响这一个功能（返回 null，调用方报「本平台不支持」）。
ZstdDecompressFileDart? lookupZstdDecompressFile() {
  final DynamicLibrary lib = _openNativeLib();
  if (!lib.providesSymbol('fushidicts_zstd_decompress_file')) return null;
  return lib.lookupFunction<_ZstdDecompressFileNative, ZstdDecompressFileDart>(
    'fushidicts_zstd_decompress_file',
  );
}

// ── 语料词元（「我库里的例句」，按需解析） ───────────────────────────────

typedef _CorpusTermsNative =
    Int32 Function(
      Pointer<Void> handle,
      Pointer<Uint8> input,
      Int32 inputLen,
      Int32 scanLength,
      Pointer<Pointer<Uint8>> out,
      Pointer<Int32> outLen,
    );
typedef CorpusTermsDart =
    int Function(
      Pointer<Void> handle,
      Pointer<Uint8> input,
      int inputLen,
      int scanLength,
      Pointer<Pointer<Uint8>> out,
      Pointer<Int32> outLen,
    );
typedef _FreeBytesNative = Void Function(Pointer<Uint8> p);
typedef FreeBytesDart = void Function(Pointer<Uint8> p);

/// `fushidicts_corpus_terms` / `fushidicts_free_bytes` 的绑定，**用到时才解析**（理由同
/// [lookupZstdDecompressFile]：这是「我库里的例句」建索引的喂入路径，随包旧库缺这个导出
/// 时只让建索引报不可用，不连累查词绑定）。线格式见 native/fushidicts/fushidicts_ffi.cpp。
({CorpusTermsDart corpusTerms, FreeBytesDart freeBytes})? lookupCorpusTerms() {
  final DynamicLibrary lib = _openNativeLib();
  if (!lib.providesSymbol('fushidicts_corpus_terms') ||
      !lib.providesSymbol('fushidicts_free_bytes')) {
    return null;
  }
  return (
    corpusTerms: lib.lookupFunction<_CorpusTermsNative, CorpusTermsDart>(
      'fushidicts_corpus_terms',
    ),
    freeBytes: lib.lookupFunction<_FreeBytesNative, FreeBytesDart>(
      'fushidicts_free_bytes',
    ),
  );
}

/// `fushidicts_lemma_candidates` / `fushidicts_free_bytes` 的绑定（查词弹窗「内容内搜索」的
/// 变形匹配：每个词元的全部候选原形，BUG-6226），用到时才解析，理由同 [lookupCorpusTerms]。
/// 与 `fushidicts_corpus_terms` 同一个签名、同一种输入，输出线格式见
/// native/fushidicts/fushidicts_ffi.cpp。
({CorpusTermsDart corpusTerms, FreeBytesDart freeBytes})?
lookupLemmaCandidates() {
  final DynamicLibrary lib = _openNativeLib();
  if (!lib.providesSymbol('fushidicts_lemma_candidates') ||
      !lib.providesSymbol('fushidicts_free_bytes')) {
    return null;
  }
  return (
    corpusTerms: lib.lookupFunction<_CorpusTermsNative, CorpusTermsDart>(
      'fushidicts_lemma_candidates',
    ),
    freeBytes: lib.lookupFunction<_FreeBytesNative, FreeBytesDart>(
      'fushidicts_free_bytes',
    ),
  );
}

// ── 词典翻阅（headwords，按需解析） ───────────────────────────────────
//
// 原生面见 native/fushidicts/fushidicts_include/fushidicts/headword_browser.hpp 与
// fushidicts_ffi.cpp 的 `fushidicts_headword_*`（spec docs/specs/2026-12-10-mdx-browse-mode.md
// §5.1）。全部整批返回，字符串 UTF-8、由对应的 free 释放。

final class FfiHeadwordRow extends Struct {
  external Pointer<Utf8> key;
  external Pointer<Utf8> reading;
  external Pointer<Utf8> viaAlias;
  @Uint32()
  external int rank;
  @Uint32()
  external int canonicalRank;
  @Int32()
  external int recordCount;
  @Int32()
  external int flags;
  external Pointer<Utf8> text;
  external Pointer<Utf8> anchor;
  external Pointer<Utf8> title;
}

final class FfiHeadwordRows extends Struct {
  external Pointer<FfiHeadwordRow> rows;
  @Int32()
  external int count;
}

final class FfiHeadwordGroup extends Struct {
  external Pointer<Utf8> dictName;
  @Int32()
  external int total;
  @Int32()
  external int totalCapped;
  external Pointer<FfiHeadwordRow> rows;
  @Int32()
  external int count;
}

final class FfiHeadwordGroups extends Struct {
  external Pointer<FfiHeadwordGroup> groups;
  @Int32()
  external int count;
  @Int32()
  external int cancelled;
}

final class FfiHeadwordSection extends Struct {
  external Pointer<Utf8> bucket;
  @Uint32()
  external int startRank;
  @Uint32()
  external int count;
}

final class FfiHeadwordSections extends Struct {
  external Pointer<FfiHeadwordSection> items;
  @Int32()
  external int count;
}

final class FfiHeadwordRecords extends Struct {
  external Pointer<Pointer<Utf8>> glossaries;
  @Int32()
  external int count;
}

final class FfiSpecialKeyPage extends Struct {
  external Pointer<Utf8> key;
  @Uint32()
  external int page;
  @Uint32()
  external int pageCount;
  @Int32()
  external int recordCount;
}

final class FfiSpecialKeyGroup extends Struct {
  external Pointer<Utf8> name;
  external Pointer<FfiSpecialKeyPage> pages;
  @Int32()
  external int count;
  @Int32()
  external int contents;
}

final class FfiSpecialKeyGroups extends Struct {
  external Pointer<FfiSpecialKeyGroup> groups;
  @Int32()
  external int count;
}

typedef _HeadwordSearchNative =
    FfiHeadwordGroups Function(
      Pointer<Void> handle,
      Pointer<Utf8> query,
      Int32 scope,
      Int32 match,
      Pointer<Pointer<Utf8>> dicts,
      Int32 dictCount,
      Pointer<Pointer<Utf8>> hiddenPrefixes,
      Pointer<Int32> hiddenCounts,
      Int32 rowsPerDict,
      Int32 channel,
      Int64 ticket,
    );
typedef HeadwordSearchDart =
    FfiHeadwordGroups Function(
      Pointer<Void> handle,
      Pointer<Utf8> query,
      int scope,
      int match,
      Pointer<Pointer<Utf8>> dicts,
      int dictCount,
      Pointer<Pointer<Utf8>> hiddenPrefixes,
      Pointer<Int32> hiddenCounts,
      int rowsPerDict,
      int channel,
      int ticket,
    );
typedef _HeadwordWindowNative =
    FfiHeadwordRows Function(
      Pointer<Void> handle,
      Pointer<Utf8> dict,
      Uint32 rank,
      Uint32 before,
      Uint32 after,
      Pointer<Pointer<Utf8>> hiddenPrefixes,
      Int32 hiddenCount,
    );
typedef HeadwordWindowDart =
    FfiHeadwordRows Function(
      Pointer<Void> handle,
      Pointer<Utf8> dict,
      int rank,
      int before,
      int after,
      Pointer<Pointer<Utf8>> hiddenPrefixes,
      int hiddenCount,
    );
typedef _HeadwordLocateNative =
    Int64 Function(
      Pointer<Void> handle,
      Pointer<Utf8> dict,
      Pointer<Utf8> key,
      Pointer<Utf8> reading,
      Pointer<Pointer<Utf8>> hiddenPrefixes,
      Int32 hiddenCount,
    );
typedef HeadwordLocateDart =
    int Function(
      Pointer<Void> handle,
      Pointer<Utf8> dict,
      Pointer<Utf8> key,
      Pointer<Utf8> reading,
      Pointer<Pointer<Utf8>> hiddenPrefixes,
      int hiddenCount,
    );
typedef _HeadwordPerDictNative<R extends Struct> =
    R Function(
      Pointer<Void> handle,
      Pointer<Utf8> dict,
      Pointer<Pointer<Utf8>> hiddenPrefixes,
      Int32 hiddenCount,
    );
typedef HeadwordPerDictDart<R extends Struct> =
    R Function(
      Pointer<Void> handle,
      Pointer<Utf8> dict,
      Pointer<Pointer<Utf8>> hiddenPrefixes,
      int hiddenCount,
    );
typedef _HeadwordRecordsNative =
    FfiHeadwordRecords Function(
      Pointer<Void> handle,
      Pointer<Utf8> dict,
      Pointer<Utf8> key,
      Pointer<Utf8> reading,
    );
typedef HeadwordRecordsDart =
    FfiHeadwordRecords Function(
      Pointer<Void> handle,
      Pointer<Utf8> dict,
      Pointer<Utf8> key,
      Pointer<Utf8> reading,
    );
typedef _HeadwordStateNative =
    Int32 Function(Pointer<Void> handle, Pointer<Utf8> dict);
typedef HeadwordStateDart =
    int Function(Pointer<Void> handle, Pointer<Utf8> dict);
typedef _HeadwordTraitsNative =
    Uint32 Function(Pointer<Void> handle, Pointer<Utf8> dict);
typedef HeadwordTraitsDart =
    int Function(Pointer<Void> handle, Pointer<Utf8> dict);
typedef _HeadwordDescriptionNative =
    Pointer<Utf8> Function(Pointer<Void> handle, Pointer<Utf8> dict);
typedef HeadwordDescriptionDart =
    Pointer<Utf8> Function(Pointer<Void> handle, Pointer<Utf8> dict);
typedef _FreeStructNative<S extends Struct> = Void Function(Pointer<S> r);
typedef FreeStructDart<S extends Struct> = void Function(Pointer<S> r);

/// `fushidicts_headword_*` 的一组绑定（翻阅读内容的那些，要查询句柄）。
class FushidictsHeadwordBindings {
  FushidictsHeadwordBindings._(DynamicLibrary lib)
    : search = lib.lookupFunction<_HeadwordSearchNative, HeadwordSearchDart>(
        'fushidicts_headword_search',
      ),
      freeGroups = lib
          .lookupFunction<
            _FreeStructNative<FfiHeadwordGroups>,
            FreeStructDart<FfiHeadwordGroups>
          >('fushidicts_free_headword_groups'),
      window = lib.lookupFunction<_HeadwordWindowNative, HeadwordWindowDart>(
        'fushidicts_headword_window',
      ),
      freeRows = lib
          .lookupFunction<
            _FreeStructNative<FfiHeadwordRows>,
            FreeStructDart<FfiHeadwordRows>
          >('fushidicts_free_headword_rows'),
      locate = lib.lookupFunction<_HeadwordLocateNative, HeadwordLocateDart>(
        'fushidicts_headword_locate',
      ),
      sections = lib
          .lookupFunction<
            _HeadwordPerDictNative<FfiHeadwordSections>,
            HeadwordPerDictDart<FfiHeadwordSections>
          >('fushidicts_headword_sections'),
      freeSections = lib
          .lookupFunction<
            _FreeStructNative<FfiHeadwordSections>,
            FreeStructDart<FfiHeadwordSections>
          >('fushidicts_free_headword_sections'),
      specialKeys = lib
          .lookupFunction<
            _HeadwordPerDictNative<FfiSpecialKeyGroups>,
            HeadwordPerDictDart<FfiSpecialKeyGroups>
          >('fushidicts_headword_special_keys'),
      freeSpecialKeys = lib
          .lookupFunction<
            _FreeStructNative<FfiSpecialKeyGroups>,
            FreeStructDart<FfiSpecialKeyGroups>
          >('fushidicts_free_special_key_groups'),
      records = lib.lookupFunction<_HeadwordRecordsNative, HeadwordRecordsDart>(
        'fushidicts_headword_records',
      ),
      freeRecords = lib
          .lookupFunction<
            _FreeStructNative<FfiHeadwordRecords>,
            FreeStructDart<FfiHeadwordRecords>
          >('fushidicts_free_headword_records'),
      state = lib.lookupFunction<_HeadwordStateNative, HeadwordStateDart>(
        'fushidicts_headword_state',
      ),
      traits = lib.lookupFunction<_HeadwordTraitsNative, HeadwordTraitsDart>(
        'fushidicts_headword_traits',
      ),
      description = lib
          .lookupFunction<_HeadwordDescriptionNative, HeadwordDescriptionDart>(
            'fushidicts_headword_description',
          ),
      freeString = lib
          .lookupFunction<Void Function(Pointer<Utf8>), _FreeStringDart>(
            'fushidicts_free_string',
          );

  final HeadwordSearchDart search;
  final FreeStructDart<FfiHeadwordGroups> freeGroups;
  final HeadwordWindowDart window;
  final FreeStructDart<FfiHeadwordRows> freeRows;
  final HeadwordLocateDart locate;
  final HeadwordPerDictDart<FfiHeadwordSections> sections;
  final FreeStructDart<FfiHeadwordSections> freeSections;
  final HeadwordPerDictDart<FfiSpecialKeyGroups> specialKeys;
  final FreeStructDart<FfiSpecialKeyGroups> freeSpecialKeys;
  final HeadwordRecordsDart records;
  final FreeStructDart<FfiHeadwordRecords> freeRecords;
  final HeadwordStateDart state;
  final HeadwordTraitsDart traits;
  final HeadwordDescriptionDart description;
  final _FreeStringDart freeString;
}

const List<String> _kHeadwordSymbols = <String>[
  'fushidicts_headword_search',
  'fushidicts_free_headword_groups',
  'fushidicts_headword_window',
  'fushidicts_free_headword_rows',
  'fushidicts_headword_locate',
  'fushidicts_headword_sections',
  'fushidicts_free_headword_sections',
  'fushidicts_headword_special_keys',
  'fushidicts_free_special_key_groups',
  'fushidicts_headword_records',
  'fushidicts_free_headword_records',
  'fushidicts_headword_state',
  'fushidicts_headword_traits',
  'fushidicts_headword_description',
];

/// 翻阅读内容的绑定，**用到时才解析**（翻阅是独立功能，不在查词绑定构造时一起解析）。
/// 原生库是硬依赖、随包发布，不存在「库比绑定旧」的降级态：缺任一导出直接抛
/// [NativeLibraryUnavailableError]（点名缺的符号），句柄类型不可空。
FushidictsHeadwordBindings lookupHeadwordBindings() {
  final DynamicLibrary lib = _openNativeLib();
  for (final String symbol in _kHeadwordSymbols) {
    if (!lib.providesSymbol(symbol)) {
      throw NativeLibraryUnavailableError(
        kFushiDictsSpec.name,
        '$symbol is not available in this build',
      );
    }
  }
  return FushidictsHeadwordBindings._(lib);
}

typedef _EnsureHeadwordIndexNative = Int32 Function(Pointer<Utf8> dir);
typedef EnsureHeadwordIndexDart = int Function(Pointer<Utf8> dir);

/// `fushidicts_ensure_headword_index`（已导入词典的 headwords.index 补建，不需要句柄），
/// 用到时才解析（理由同 [lookupEnsureRedirectFlag]）。返回 1 已建 / 0 已是最新 / 2 不是
/// 简单词典（不建）/ -1 读不了或写不了；整本扫描（大词典秒级），放后台 isolate。
EnsureHeadwordIndexDart? lookupEnsureHeadwordIndex() {
  final DynamicLibrary lib = _openNativeLib();
  if (!lib.providesSymbol('fushidicts_ensure_headword_index')) return null;
  return lib
      .lookupFunction<_EnsureHeadwordIndexNative, EnsureHeadwordIndexDart>(
        'fushidicts_ensure_headword_index',
      );
}

typedef _EnsureInlinedStylesheetsNative = Int32 Function(Pointer<Utf8> dir);
typedef EnsureInlinedStylesheetsDart = int Function(Pointer<Utf8> dir);

/// `fushidicts_ensure_inlined_stylesheets`（已导入词典 styles.css 首行「已内联样式表」
/// 标记的补写，不需要句柄），用到时才解析（理由同 [lookupEnsureRedirectFlag]）。返回
/// 1 已写 / 0 无需处理（没有 styles.css 或已有标记）/ 2 不是简单词典（不动）/ -1 读不了
/// 或写不了；缺标记时要扫记录，放后台 isolate。
EnsureInlinedStylesheetsDart? lookupEnsureInlinedStylesheets() {
  final DynamicLibrary lib = _openNativeLib();
  if (!lib.providesSymbol('fushidicts_ensure_inlined_stylesheets')) return null;
  return lib.lookupFunction<
    _EnsureInlinedStylesheetsNative,
    EnsureInlinedStylesheetsDart
  >('fushidicts_ensure_inlined_stylesheets');
}

typedef _HeadwordCancelNative = Int64 Function(Int32 channel);
typedef HeadwordCancelDart = int Function(int channel);

/// `fushidicts_headword_cancel`（作废一个通道上此前发出的检索票据、返回下一张票据），
/// 用到时才解析。进程全局、不需要句柄：发起检索的宿主 isolate 直接调它，才能作废引擎
/// isolate 里**正在跑**的那次检索（引擎 isolate 串行执行命令，经它转发的取消只能排在
/// 被取消的检索之后）。
HeadwordCancelDart? lookupHeadwordCancel() {
  final DynamicLibrary lib = _openNativeLib();
  if (!lib.providesSymbol('fushidicts_headword_cancel')) return null;
  return lib.lookupFunction<_HeadwordCancelNative, HeadwordCancelDart>(
    'fushidicts_headword_cancel',
  );
}
