/// 漫画 OCR 引擎身份——**唯一登记源**。
///
/// 以前引擎身份散在三处：app 的 `MangaOcrEngineId` / `MangaOcrEnginePreference` 两个
/// enum 各自手写 `'local_onnx'` 等字符串映射，截屏识字的 `ScreenOcrEngineSetting` 又写
/// 一份；manga.json 的 `ocr.engine` 署名在各引擎的整卷实现里手写字面量；重开书恢复
/// 逐页缓存靠一张手维护的「引擎 → 缓存目录前缀」表，新增引擎漏一行，该引擎被打断的
/// 成果就读不回来（BUG-4827）。
///
/// 现在每个引擎在这里写一次：wire 名（偏好值、manga.json 署名、CLI `--engine` 值域
/// 都是它，冻结不改）、走不走逐页流水线（[pageCache]）、逐页缓存目录的签名口径。
/// 其余地方一律从这里派生；新增引擎只加一个枚举值，`switch` 漏接的地方编译不过。
library;

/// 本地 ONNX 逐页缓存目录名（签名）的固定前缀；常量形式给 `kLocalMangaOcrEngineSignature`
/// 等需要编译期常量的地方用，[MangaOcrEngineId.localOnnx] 登记的就是它。
const String kLocalOnnxSignaturePrefix = 'local-onnx-';

const Set<String> _kNonSpecificOcrCacheLanguageSubtags = <String>{
  'und',
  'mul',
  'zxx',
  'mis',
  'all',
};

/// Normalize any OCR language tag (`hi`, `hi-IN`, `hi-in`, `HI_Deva`, `zh-Hans`,
/// `ja-JP`, ...) into the canonical lowercased primary subtag used for Google
/// Lens wire requests and per-page OCR cache signatures (`system_ocr_v2_<lang>`,
/// `google-lens-v2-niratan-<lang>`).
///
/// Empty, non-specific (`und`/`mul`/`zxx`/`mis`/`all`/`multi`), or malformed
/// tags fall back to [fallback].
String normalizeMangaOcrCacheLanguage(String? raw, {String fallback = 'ja'}) {
  final String trimmed = raw?.trim().toLowerCase() ?? '';
  if (trimmed.isEmpty) return fallback;
  final String primary = trimmed.split(RegExp(r'[-_]')).first;
  final bool looksLikeLanguage =
      RegExp(r'^[a-z]{2,3}$').hasMatch(primary) &&
      !_kNonSpecificOcrCacheLanguageSubtags.contains(primary);
  return looksLikeLanguage ? primary : fallback;
}

/// 逐页缓存的磁盘格式（冻结持久化名，见 `manga_ocr_page_cache_store.dart`）。
///
/// 两种格式是历史遗留：本地 ONNX 存识别原始结果（[pageResultByName]，按页名命名，
/// 旧版缓存只补行几何就能升级要用到原始块），Lens / 系统 OCR 存 mokuro 页
/// （[imageByIndex]，按页号命名）。合成一种属于改持久化格式，归第 3 批的单次迁移。
enum MangaOcrPageCacheFormat { pageResultByName, imageByIndex }

/// 逐页缓存目录名（签名）由什么决定。
enum MangaOcrSignatureScope {
  /// 已安装模型的内容指纹 + 流水线版本（`resolveLocalMangaOcrEngineSignature`）。
  /// 重开书恢复只认**当前**签名：别的模型 / 旧版本的目录不收。
  installedModel,

  /// 固定的带版本前缀 + 识别语言（[MangaOcrEngineId.languageSignature]）。重开书
  /// 恢复按前缀认领所有语言的目录。
  language,
}

enum MangaOcrEngineId {
  /// 本机 ONNX 模型（fushi_engine 的检测 + 识别流水线）。
  localOnnx(
    wireName: 'local_onnx',
    pageCache: MangaOcrPageCacheFormat.pageResultByName,
    signatureScope: MangaOcrSignatureScope.installedModel,
    signaturePrefix: kLocalOnnxSignaturePrefix,
  ),

  /// 设备自带的文字识别（Android ML Kit 打包模型 / Apple Vision /
  /// Windows.Media.Ocr）。装完即用、完全离线、零上传，但对竖排气泡和手写体
  /// 明显不如 manga-ocr——它是兜底档，不是主力，UI 上必须如实这么说。
  ///
  /// 签名前缀带版本：`v2` 起切片识别 + 跨片合并（BUG-2767），v1 目录不再被认领。
  systemOcr(
    wireName: 'system_ocr',
    pageCache: MangaOcrPageCacheFormat.imageByIndex,
    signatureScope: MangaOcrSignatureScope.language,
    signaturePrefix: 'system_ocr_v2_',
  ),

  /// Google Lens（上传页图，要单独同意）。`ja` 的完整签名与历史常量
  /// `google-lens-v2-niratan-ja` 逐字节相同。
  googleLens(
    wireName: 'google_lens',
    pageCache: MangaOcrPageCacheFormat.imageByIndex,
    signatureScope: MangaOcrSignatureScope.language,
    signaturePrefix: 'google-lens-v2-niratan-',
  ),

  /// 外部 mokuro CLI：整卷交给外部进程，产物是 `.mokuro`，不走逐页流水线。
  externalMokuro(wireName: 'external_mokuro'),

  /// 已配对的 Fushi 主机：整卷上传给对端跑，对端写回 manga.json，不走本机流水线。
  pairedHost(wireName: 'paired_host');

  const MangaOcrEngineId({
    required this.wireName,
    this.pageCache,
    this.signatureScope,
    this.signaturePrefix,
  }) : assert((pageCache == null) == (signatureScope == null)),
       assert((pageCache == null) == (signaturePrefix == null));

  /// 冻结的 wire 名：偏好 `manga_ocr_engine_preference` 的值、manga.json
  /// `ocr.engine` 署名、ctl / CLI `--engine` 的值域。
  final String wireName;

  /// 逐页缓存格式；null = 不走本机逐页流水线（外部 CLI / 配对主机整卷产出）。
  final MangaOcrPageCacheFormat? pageCache;

  /// 逐页缓存目录名的口径（[pageCache] 非 null 时必有）。
  final MangaOcrSignatureScope? signatureScope;

  /// 逐页缓存目录名的固定前缀（带版本号，换版本即作废旧目录）。
  final String? signaturePrefix;

  /// 是否由本机整卷流水线（`MangaOcrVolumeRunner`）逐页识别、逐页缓存。
  bool get runsPerPage => pageCache != null;

  /// 按语言定签名的引擎在 [language] 下的缓存目录名 / manga.json 引擎签名。
  ///
  /// 统一经 [normalizeMangaOcrCacheLanguage] 归一，确保向导、阅读器、库页、自动 OCR
  /// 对 `hi` / `hi-IN` / `hi-in` / `zh-Hans` / `ja-JP` 产出同一份缓存目录签名。
  String languageSignature(String language) {
    if (signatureScope != MangaOcrSignatureScope.language) {
      throw StateError('$name has no language-scoped signature');
    }
    return '$signaturePrefix${normalizeMangaOcrCacheLanguage(language)}';
  }

  /// wire 名 → 引擎；不认识（旧版本 / 手改 / `auto`）返回 null。
  static MangaOcrEngineId? fromWireName(String raw) {
    final String key = raw.trim();
    for (final MangaOcrEngineId id in values) {
      if (id.wireName == key) return id;
    }
    return null;
  }

  /// `manga_ocr_out/_pages/` 下的目录 [directoryName] 是哪个按语言定签名的引擎的
  /// 逐页缓存（重开书恢复按它认领）。按模型定签名的本地引擎不在这里认领：只有当前
  /// 已安装模型的那个签名才可恢复，由调用方按解析出的签名精确比对。
  static MangaOcrEngineId? ownerOfLanguageCacheDirectory(String directoryName) {
    for (final MangaOcrEngineId id in values) {
      if (id.signatureScope == MangaOcrSignatureScope.language &&
          directoryName.startsWith(id.signaturePrefix!)) {
        return id;
      }
    }
    return null;
  }
}
