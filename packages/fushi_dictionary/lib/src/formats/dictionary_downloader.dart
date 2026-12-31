import 'dart:io';
import 'dart:ui';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

/// BUG-1493：词典下载 / 索引拉取所用 [Dio] 的**进程级装配钩子**。
///
/// 词典源全部托管在 `github.com` / `raw.githubusercontent.com` / `huggingface.co`
/// （见下方 base 常量），而本包一直用裸 `Dio()` 出站：Dio 默认的 `IOHttpClientAdapter`
/// 建出来的 `HttpClient` 其 `findProxy` 为 null，**既不读 `HTTP_PROXY`/`HTTPS_PROXY`
/// 环境变量，也不读 Windows 注册表里的系统代理**。于是在一台开着代理、浏览器能秒开
/// GitHub 的机器上，app 里下同一个 30MB 词典包却是直连——慢到进度条像卡死，或者干脆
/// 挂住（本链路此前还没有任何超时）。
///
/// 代理解析层 `applyAppProxy` 住在 `fushi` 应用侧（它要读偏好、跑 `reg query` /
/// `scutil` / `gsettings`），而 `fushi_dictionary` 是被 `fushi` 依赖的下游包，不能反向
/// import。故这里留一个与 `appUserProxyReader` 同款的进程级注入点：应用启动时接线，
/// 未接线（单测 / popup 等精简入口）时回退裸 `Dio()`，行为与接线前逐字等价。
///
/// **钩子交出的是整个 [Dio]，而不是一个 `HttpClient`**：装代理要碰
/// `IOHttpClientAdapter`，而它的构造参数名在 dio 5.x 内部变过
/// （`onHttpClientCreate` → `createHttpClient`），本包与 app 各自解析到的 dio 版本并不
/// 相同（app 锁在 5.1.2、本包 5.11）。把 adapter 的装配留在 app 侧，本包就只依赖
/// 两版都稳定的 `Dio` / `BaseOptions` 表面，不会出现「包内 analyze 绿、app 编译红」。
Future<Dio> Function()? dictionaryDioFactory;

/// 连接建立（DNS + TCP + TLS）预算。GitHub 直连在国内时好时坏，给足重试余量后仍连不上
/// 就该报错，而不是把用户永远留在「正在更新…」上。
const Duration kDictionaryConnectTimeout = Duration(seconds: 30);

/// **两个数据块之间**的最大间隔（不是整包总时长——大词典包本来就要下几分钟）。
/// 用来把「服务器把连接晾着不发数据」这种静默挂死变成一个可见的失败。
const Duration kDictionaryStallTimeout = Duration(seconds: 60);

/// 词典链路统一的出站 [Dio]：代理来自 [dictionaryDioFactory]，超时在这里兜底钉死
/// （工厂给的 Dio 也一样要吃这两条预算，避免「接了代理反而丢了超时」）。
/// 调用方负责 `close()`。
Future<Dio> createDictionaryDio() async {
  final Dio dio = await dictionaryDioFactory?.call() ?? Dio();
  dio.options.connectTimeout = kDictionaryConnectTimeout;
  dio.options.receiveTimeout = kDictionaryStallTimeout;
  return dio;
}

/// 单个候选地址的传输实现：把 [url] 下到 [destPath]，进度经 [onReceiveProgress]
/// 回报（`total` 未知时为 -1），[cancelToken] 置位即停。
///
/// 失败**必须**抛 [DioError]（取消用 [DioErrorType.cancel]，连不上 / 超时 / 已答复
/// 的错误状态码各用对应的 type）：候选回退（[isDictionaryTransportFailure]）、
/// 失败归因与「取消不算失败」的判据全按 [DioError] 写，换了传输也不能换契约。
///
/// [handoff] 非 null 时调用方要求这次传输**跨进程可接管**：能在进程死后继续跑的
/// 传输（iOS 系统后台会话）必须把它与任务一起持久化，供下一个进程经
/// [dictionaryDownloadRecovery] 接回；进程内传输随进程一起死，忽略它即可。
typedef DictionaryDownloadTransport =
    Future<void> Function({
      required String url,
      required String destPath,
      required void Function(int received, int total) onReceiveProgress,
      CancelToken? cancelToken,
      DictionaryDownloadHandoff? handoff,
    });

/// 默认传输：进程内 [Dio]（代理与超时见 [createDictionaryDio]）。进程死了下载就没了，
/// [handoff] 无处可交，忽略。
Future<void> dioDictionaryDownloadTransport({
  required String url,
  required String destPath,
  required void Function(int received, int total) onReceiveProgress,
  CancelToken? cancelToken,
  DictionaryDownloadHandoff? handoff,
}) async {
  final Dio dio = await createDictionaryDio();
  try {
    await dio.download(
      url,
      destPath,
      cancelToken: cancelToken,
      options: Options(followRedirects: true, maxRedirects: 5),
      onReceiveProgress: onReceiveProgress,
    );
  } finally {
    dio.close();
  }
}

/// 词典包下载的**传输层**装配钩子（BUG-3887）。
///
/// 未接线（桌面 / Android / 单测）时用 [dioDictionaryDownloadTransport]。iOS 上进程
/// 切到后台几十秒即被挂起，进程内的 socket 跟着停，几 GB 的词典包永远下不完；app
/// 在启动时把它接成系统后台 `URLSession`（`ios_background_download.dart`），传输
/// 交给系统守护进程，app 挂起期间照常下载。与 [dictionaryDioFactory] 同一套装配方向。
DictionaryDownloadTransport? dictionaryDownloadTransport;

/// 一次**跨进程可接管**的词典下载的持久化描述（BUG-3887 续）。
///
/// iOS 系统后台会话的任务在 app 进程被系统回收后照常在守护进程里跑；新进程要接着
/// 用它，就得知道它是哪本词典的哪个候选、下到哪、下完怎么导入。这些随任务一起持久化
/// （[toJson]），新进程经 [dictionaryDownloadRecovery] 拿回来，交给
/// [DictionaryDownloader.resume] 续上候选回退，再按 [payload] 走原导入流程。
@immutable
class DictionaryDownloadHandoff {
  const DictionaryDownloadHandoff({
    required this.url,
    required this.candidates,
    required this.candidateIndex,
    required this.destPath,
    required this.payload,
  });

  /// 原址（[DictionaryDownloadException.url] 与落盘文件名都取自它）。
  final String url;

  /// [dictionaryDownloadCandidates] 展开的候选序列（持久化的是**当时**的序列：
  /// 新进程的镜像清单可能已经变了，续传必须按原序列走完剩下的候选）。
  final List<String> candidates;

  /// 当前这次传输用的是 [candidates] 的第几个。
  final int candidateIndex;

  /// 落盘位置。
  final String destPath;

  /// 调用方的导入配方（不透明 JSON，本包不解读）。
  final Map<String, Object?> payload;

  /// 当前候选地址。
  String get candidate => candidates[candidateIndex];

  DictionaryDownloadHandoff atCandidate(int index) => DictionaryDownloadHandoff(
    url: url,
    candidates: candidates,
    candidateIndex: index,
    destPath: destPath,
    payload: payload,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'url': url,
    'candidates': candidates,
    'candidateIndex': candidateIndex,
    'destPath': destPath,
    'payload': payload,
  };

  /// 解析 [toJson] 的产物；字段缺失 / 类型不对 / 下标越界返回 null（记录坏了 = 没人
  /// 接得住，调用方按孤儿处理）。
  static DictionaryDownloadHandoff? tryParse(Object? json) {
    if (json is! Map) return null;
    final Object? url = json['url'];
    final Object? candidates = json['candidates'];
    final Object? index = json['candidateIndex'];
    final Object? destPath = json['destPath'];
    final Object? payload = json['payload'];
    if (url is! String ||
        candidates is! List ||
        index is! int ||
        destPath is! String ||
        payload is! Map) {
      return null;
    }
    if (candidates.isEmpty || candidates.any((Object? c) => c is! String)) {
      return null;
    }
    if (index < 0 || index >= candidates.length) return null;
    return DictionaryDownloadHandoff(
      url: url,
      candidates: List<String>.unmodifiable(candidates.cast<String>()),
      candidateIndex: index,
      destPath: destPath,
      payload: Map<String, Object?>.unmodifiable(
        payload.map(
          (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
        ),
      ),
    );
  }
}

/// 上一个进程发起、本进程接管的一次在途下载（BUG-3887 续）。
abstract interface class AdoptedDictionaryDownload {
  DictionaryDownloadHandoff get handoff;

  /// 等它落盘到 [DictionaryDownloadHandoff.destPath]：任务还在跑就接上进度等它跑完，
  /// 进程不在时已经下完就立即完成，已经失败就抛同一份失败。失败契约同
  /// [DictionaryDownloadTransport]（一律 [DioError]）。**只能调一次**；结束后记录即释放。
  Future<void> wait({
    required void Function(int received, int total) onReceiveProgress,
    CancelToken? cancelToken,
  });

  /// 没人要了：取消任务、删掉已交付的文件、释放记录。
  Future<void> discard();
}

/// 列出上一个进程留下的在途词典下载（BUG-3887 续）。由支持跨进程传输的平台在启动时
/// 接线（iOS：`ios_background_download.dart`）；未接线 = 没有可接管的下载。
typedef DictionaryDownloadRecovery =
    Future<List<AdoptedDictionaryDownload>> Function();

/// 见 [DictionaryDownloadRecovery]。
DictionaryDownloadRecovery? dictionaryDownloadRecovery;

/// 候选地址解析钩子（BUG-2188）：把 catalog 里的**一个**下载地址展开成按优先级排序的
/// 候选序列（首位必须是原址）。app 在启动时接线成 GitHub 公共镜像展开
/// （`installDictionaryUrlCandidatesResolver`）；未接线时（单测 / popup 等精简入口）
/// 回退成「只有原址」，行为与接线前逐字等价。
///
/// **为什么是钩子而不是包内常量**：镜像清单的唯一真相源是 app 侧
/// `utils/net/github_mirrors.dart`（更新检查 / Mihon / 着色器三条链路共用），而
/// `fushi_dictionary` 是它的**下游**包，反向 import 不了。与 [dictionaryDioFactory]
/// 同一套装配方向。
List<String> Function(String url)? dictionaryUrlCandidatesResolver;

/// 下载 [url] 时的落盘文件名：只取原址路径最后一段的**纯文件名**。
///
/// `Uri.pathSegments` 返回的是**解码后**的片段：`..%2F..%2Fx` 会变成 `../../x`，
/// `%2Fabs%2Fpath` 会让 `path.join` 直接返回绝对路径，写到临时目录以外。下载地址
/// 又来自第三方远端 index（每次更新检查都能改，明文 http 时还可能被中间人篡改），
/// 所以这里先把反斜杠归一再取 basename，空名 / `.` / `..` 以及路径为空的地址（如
/// `https://host/`，原先 `pathSegments.last` 直接抛 StateError）一律回落固定名。
String dictionaryDownloadFileName(String url) {
  const String fallback = 'dictionary.zip';
  final List<String> segments = Uri.parse(url).pathSegments;
  if (segments.isEmpty) return fallback;
  final String name = path.posix.basename(segments.last.replaceAll(r'\', '/'));
  if (name.isEmpty || name == '.' || name == '..') return fallback;
  return name;
}

/// [url] 的候选地址序列。恒非空、首位恒为 [url]、无重复。
List<String> dictionaryDownloadCandidates(String url) {
  final List<String> resolved =
      dictionaryUrlCandidatesResolver?.call(url) ?? const <String>[];
  return <String>{url, ...resolved}.toList(growable: false);
}

/// 下载失败的传输层归因。UI 据此选人话文案，**不再把 `DioError.toString()` 直接甩给
/// 用户**（BUG-2188：那串英文被单行标题截成 `DioError [connection ...`）。
enum DictionaryDownloadFailureKind {
  /// 连不上：DNS / TCP / TLS 在 [kDictionaryConnectTimeout] 内没建起来。
  /// 国内直连 huggingface.co / github.com 的典型形态。
  connectTimeout,

  /// 连上了但服务器把连接晾着：两个数据块间隔超过 [kDictionaryStallTimeout]。
  stallTimeout,

  /// 连接被拒 / 中断 / 证书失败。
  connectionError,

  /// 服务器**已经答复**了一个错误状态（404 / 403 / 5xx）。换镜像没用。
  badResponse,

  /// 用户取消。
  cancelled,

  /// 其它（含解压/落盘等非传输失败）。
  other,
}

/// 把任意异常归因成 [DictionaryDownloadFailureKind]。
DictionaryDownloadFailureKind classifyDictionaryDownloadFailure(Object error) {
  if (error is DictionaryDownloadException) return error.kind;
  if (error is! DioError) return DictionaryDownloadFailureKind.other;
  switch (error.type) {
    case DioErrorType.connectionTimeout:
      return DictionaryDownloadFailureKind.connectTimeout;
    case DioErrorType.receiveTimeout:
    case DioErrorType.sendTimeout:
      return DictionaryDownloadFailureKind.stallTimeout;
    case DioErrorType.connectionError:
    case DioErrorType.badCertificate:
      return DictionaryDownloadFailureKind.connectionError;
    case DioErrorType.badResponse:
      return DictionaryDownloadFailureKind.badResponse;
    case DioErrorType.cancel:
      return DictionaryDownloadFailureKind.cancelled;
    case DioErrorType.unknown:
      // dio 5.1 把 SocketException / TlsException 一律塞进 unknown 的 `error` 里。
      final Object? inner = error.error;
      if (inner is SocketException || inner is TlsException) {
        return DictionaryDownloadFailureKind.connectionError;
      }
      return DictionaryDownloadFailureKind.other;
  }
}

/// [error] 是否「这一跳根本没送到 / 没拿到响应」——只有这种失败才值得换下一个候选
/// 重来。服务器已答复的状态错误（404 / 403）换镜像拿到的是同一份 404，回退只会
/// 掩盖真正原因；取消更不该重试。与 app 侧 `isTransportFailure` 同一条判据。
bool isDictionaryTransportFailure(Object error) {
  switch (classifyDictionaryDownloadFailure(error)) {
    case DictionaryDownloadFailureKind.connectTimeout:
    case DictionaryDownloadFailureKind.stallTimeout:
    case DictionaryDownloadFailureKind.connectionError:
      return true;
    case DictionaryDownloadFailureKind.badResponse:
    case DictionaryDownloadFailureKind.cancelled:
    case DictionaryDownloadFailureKind.other:
      return false;
  }
}

/// 词典下载失败（BUG-2188）。
///
/// 存在的理由：调用方以前只能拿到最后一个 `DioError`，既不知道**试过哪些地址**，也
/// 没有稳定的归因可用来选文案。这个异常把三件事一起带出来：归因 [kind]、原始地址
/// [url]、实际试过的 [attemptedUrls]，[toString] 则给出可直接进错误日志/详情框的全文。
class DictionaryDownloadException implements Exception {
  DictionaryDownloadException({
    required this.url,
    required this.attemptedUrls,
    required this.cause,
  }) : kind = classifyDictionaryDownloadFailure(cause);

  /// catalog 里的原始地址。
  final String url;

  /// 本次实际试过的地址（含原址与镜像），按尝试顺序。
  final List<String> attemptedUrls;

  /// 最后一个候选抛出的异常。
  final Object cause;

  final DictionaryDownloadFailureKind kind;

  /// 原始地址的主机名，UI 用来说清「连不上的是谁」。
  String get host => Uri.tryParse(url)?.host ?? '';

  /// 服务器答复的 HTTP 状态码（仅 [DictionaryDownloadFailureKind.badResponse] 有值）。
  int? get statusCode {
    final Object c = cause;
    return c is DioError ? c.response?.statusCode : null;
  }

  @override
  String toString() {
    final StringBuffer buffer = StringBuffer()
      ..writeln('DictionaryDownloadException: ${kind.name}')
      ..writeln('url: $url');
    if (attemptedUrls.length > 1) {
      buffer.writeln('attempted (${attemptedUrls.length}):');
      for (final String attempt in attemptedUrls) {
        buffer.writeln('  - $attempt');
      }
    }
    final int? status = statusCode;
    if (status != null) buffer.writeln('status: $status');
    buffer.write('cause: $cause');
    return buffer.toString();
  }
}

enum DictionaryCategory {
  jaEn,
  jaJa,
  jaOther,
  grammar,
  kanji,
  frequency,
  names,
  supplementary,

  /// 非日语学习语言的「学习语言→释义语言」双语词典分组。
  bilingual,

  /// 非日语学习语言的单语词典分组。
  monolingual,
}

class RecommendedDictionary {
  const RecommendedDictionary({
    required this.name,
    required this.url,
    required this.description,
    required this.matchPrefix,
    required this.category,
    required this.sizeEstimate,
    this.langCode,
  });

  final String name;
  final String url;
  final String description;
  final String matchPrefix;
  final DictionaryCategory category;
  final String sizeEstimate;

  /// ISO 639-1 code for language-based auto-selection.
  /// e.g. 'en' for JMdict English, 'de' for JMdict German.
  final String? langCode;

  /// TODO-1075：本条目对应的**远端 index.json 可访问 URL**（供在线更新检查拉
  /// revision 比对；见 [DictionaryUpdateService.fetchRemoteIndexResult]）。
  ///
  /// 只有确实提供「与 zip 分离的、可 HTTP GET 到 index.json」端点的来源才非 null：
  /// - yomidevs `jmdict-yomitan` releases：sibling `<X>.json`（把 `.zip` 换 `.json`，
  ///   实测 JMdict/KANJIDIC/JMnedict/Forms 等全部 200）。
  /// - wty（HuggingFace daxida/wty-release）：`.../latest/index/wty-ja-<lang>-index.json
  ///   ?download=true`（与 zip 路径不同构，单独派生）。
  ///
  /// 其余来源（MarvNC / Kuuuube git-raw、grammar/frequency 打包等）**没有**分离的
  /// index 端点，返回 null → catalog 导入不置 `isUpdatable`，可更新性完全交回词典包
  /// 自身 index.json 的声明（不误标不可更新来源为可更新，避免对无源词典发更新请求）。
  ///
  /// 这是把「可更新性」的权威信号锚定在 catalog（我们控制的来源真值），而不是脆弱地
  /// 依赖第三方包内是否碰巧声明 `isUpdatable`——修 TODO-1075 的初装 gate 空档。
  String? get indexUrl {
    const String yomidevsPrefix =
        'https://github.com/yomidevs/jmdict-yomitan/releases/latest/download/';
    if (url.startsWith(yomidevsPrefix) && url.endsWith('.zip')) {
      return '${url.substring(0, url.length - '.zip'.length)}.json';
    }
    // wty: .../latest/dict/<src>/<tgt>/wty-<src>-<tgt>.zip
    //   →  .../latest/index/wty-<src>-<tgt>-index.json?download=true
    // （对任意语言对同构；ja 与非 ja 学习语言共用一条派生规则，实测非 ja 对
    // 的 index 端点同样 200，如 wty-en-zh-index.json。）
    final RegExp wtyRe = RegExp(
      r'^(https://huggingface\.co/datasets/daxida/wty-release/resolve/main/latest)/dict/[a-z-]+/[a-z-]+/(wty-[a-z-]+)\.zip$',
    );
    final RegExpMatch? m = wtyRe.firstMatch(url);
    if (m != null) {
      final String base = m.group(1)!;
      final String stem = m.group(2)!;
      return '$base/index/$stem-index.json?download=true';
    }
    return null;
  }

  /// TODO-1075：本条目是否可作为「可在线更新」的来源导入（存在分离 index 端点）。
  bool get isCatalogUpdatable => indexUrl != null;
}

const String _jmdictBase =
    'https://github.com/yomidevs/jmdict-yomitan/releases/latest/download';
const String _marvBase =
    'https://raw.githubusercontent.com/MarvNC/yomitan-dictionaries/master/dl';
const String _kuuuubeBase =
    'https://github.com/Kuuuube/yomitan-dictionaries/raw/main/dictionaries';
const String _wtyBase =
    'https://huggingface.co/datasets/daxida/wty-release/resolve/main/latest/dict';

class DictionaryDownloader {
  DictionaryDownloader._();

  /// All target languages with at least one available dictionary.
  /// Keys are ISO 639-1 codes, values are native display names.
  static const Map<String, String> availableLanguages = {
    'ja': '日本語',
    'en': 'English',
    'zh': '中文',
    'ko': '한국어',
    'de': 'Deutsch',
    'es': 'Español',
    'fr': 'Français',
    'ru': 'Русский',
    'nl': 'Nederlands',
    'hu': 'Magyar',
    'sl': 'Slovenščina',
    'sv': 'Svenska',
    'it': 'Italiano',
    'pt': 'Português',
    'vi': 'Tiếng Việt',
    'th': 'ไทย',
    'id': 'Bahasa Indonesia',
    'pl': 'Polski',
    'mn': 'Монгол',
    'tr': 'Türkçe',
    'cs': 'Čeština',
    'el': 'Ελληνικά',
    'ms': 'Bahasa Melayu',
    'hi': 'हिन्दी',
  };

  /// Language codes where a main wty-ja-{lang}.zip exists.
  static const Set<String> _wtyMainLanguages = {
    'en',
    'zh',
    'ko',
    'it',
    'pt',
    'vi',
    'th',
    'id',
    'pl',
    'de',
    'fr',
    'es',
    'ru',
    'nl',
    'tr',
    'cs',
    'el',
    'ms',
  };

  /// Creates a Wiktionary bilingual entry for [langCode].
  /// Returns null if already in [catalog] or unsupported.
  static RecommendedDictionary? wtyDictForLang(String langCode) {
    if (langCode == 'ja') return null;
    final bool isMain = _wtyMainLanguages.contains(langCode);
    // 仅有 `-gloss.zip` 的目标语言：若人工目录里还没有该释义语言的 jaOther 条目
    // （如 hi；hu/sl/sv/mn 已有 JMdict / 日・モ辞典），动态补上对应 gloss 包。
    final bool isGlossFallback =
        !isMain &&
        _wtyGlossOnlyTargets.contains(langCode) &&
        !catalog.any(
          (d) =>
              d.category == DictionaryCategory.jaOther &&
              d.langCode == langCode,
        );
    if (!isMain && !isGlossFallback) return null;
    final ({String stem, String url, String sizeEstimate}) spec =
        _wtyArchiveSpec('ja', langCode);
    if (catalog.any((d) => d.matchPrefix == spec.stem)) return null;
    final String name = availableLanguages[langCode] ?? langCode.toUpperCase();
    return RecommendedDictionary(
      name: 'Wiktionary JA-${langCode.toUpperCase()} ($name)',
      url: spec.url,
      description: 'Wiktionary Japanese–$name',
      matchPrefix: spec.stem,
      category: DictionaryCategory.jaOther,
      sizeEstimate: spec.sizeEstimate,
      langCode: langCode,
    );
  }

  /// Returns [catalog] extended with a dynamic wty entry for [langCode].
  static List<RecommendedDictionary> catalogForLang(String langCode) {
    final List<RecommendedDictionary> result = catalog.toList();
    final RecommendedDictionary? wty = wtyDictForLang(langCode);
    if (wty != null) result.add(wty);
    return result;
  }

  // ── 学习语言维度（非日语） ──────────────────────────────────────────
  //
  // wty-release 语言对矩阵实测快照（2026-12-22，逐语言枚举 HuggingFace tree API
  // 并校验 zip / index 端点）：
  // - [availableLanguages] 的 24 种语言全部存在源语言目录；
  // - [_wtyGlossOnlyTargets]（hu/sl/sv/mn/hi）作为目标语言时上游只发布
  //   `wty-<src>-<tgt>-gloss.zip`（无 `wty-<src>-<tgt>.zip`）；
  // - [_wtyMissingTargetsBySource] 统一登记各受限源语言缺失的目标语言
  //   （`hi` 仅发布 17 个主目标包，无 `hi-hi` 单语包，亦缺 hu/sl/sv/id/mn/cs）。
  // 快照可能随上游再生成漂移，下载失败路径由 UI 层既有错误提示兜底。

  /// wty 上只发布 `wty-<src>-<tgt>-gloss.zip`（无主包 `wty-<src>-<tgt>.zip`）的目标语言。
  static const Set<String> _wtyGlossOnlyTargets = {
    'hu',
    'sl',
    'sv',
    'mn',
    'hi',
  };

  /// wty 上目标语言覆盖不全的源语言 → 缺失的目标语言集合。
  static const Map<String, Set<String>> _wtyMissingTargetsBySource = {
    'hu': _wtyGlossOnlyTargets,
    'sl': _wtyGlossOnlyTargets,
    'sv': _wtyGlossOnlyTargets,
    'id': _wtyGlossOnlyTargets,
    'mn': _wtyGlossOnlyTargets,
    'hi': {'hi', 'hu', 'sl', 'sv', 'id', 'mn', 'cs'},
  };

  /// Derives the published wty archive stem, download URL, and size estimate
  /// for ([srcLang], [tgtLang]), shared by [wtyDictForLang] and [wtyPairDict].
  static ({String stem, String url, String sizeEstimate}) _wtyArchiveSpec(
    String srcLang,
    String tgtLang,
  ) {
    final bool glossOnly = _wtyGlossOnlyTargets.contains(tgtLang);
    final String stem = glossOnly
        ? 'wty-$srcLang-$tgtLang-gloss'
        : 'wty-$srcLang-$tgtLang';
    return (
      stem: stem,
      url: '$_wtyBase/$srcLang/$tgtLang/$stem.zip',
      sizeEstimate: glossOnly ? '~1 MB' : '~10 MB',
    );
  }

  /// Whether wty publishes a downloadable Yomitan zip for this pair.
  static bool wtyPairAvailable(String srcLang, String tgtLang) {
    if (!availableLanguages.containsKey(srcLang) ||
        !availableLanguages.containsKey(tgtLang)) {
      return false;
    }
    final Set<String>? missing = _wtyMissingTargetsBySource[srcLang];
    return missing == null || !missing.contains(tgtLang);
  }

  /// Builds the wty entry for learning [srcLang] glossed in [tgtLang].
  /// Returns null when the pair is not published.
  static RecommendedDictionary? wtyPairDict({
    required String srcLang,
    required String tgtLang,
  }) {
    if (!wtyPairAvailable(srcLang, tgtLang)) return null;
    final String srcName = availableLanguages[srcLang]!;
    final String tgtName = availableLanguages[tgtLang]!;
    final bool mono = srcLang == tgtLang;
    final ({String stem, String url, String sizeEstimate}) spec =
        _wtyArchiveSpec(srcLang, tgtLang);
    return RecommendedDictionary(
      name: mono
          ? 'Wiktionary ${srcLang.toUpperCase()}-${srcLang.toUpperCase()} '
                '($srcName)'
          : 'Wiktionary ${srcLang.toUpperCase()}-${tgtLang.toUpperCase()} '
                '($tgtName)',
      url: spec.url,
      description: mono
          ? 'Wiktionary $srcName'
          : 'Wiktionary $srcName–$tgtName',
      matchPrefix: spec.stem,
      category: mono
          ? DictionaryCategory.monolingual
          : DictionaryCategory.bilingual,
      sizeEstimate: spec.sizeEstimate,
      langCode: tgtLang,
    );
  }

  /// Default learning language for recommended dictionary pickers and CLI/ctl
  /// queries when the caller omits an explicit `learning` parameter: uses the
  /// primary BCP-47 language subtag of [defaultContentLanguage] (e.g. `hi`,
  /// `hi-IN` → `hi`, `zh-Hans` → `zh`) when present in [availableLanguages],
  /// otherwise falls back to `'ja'`.
  static String initialLearningLanguage(String? defaultContentLanguage) {
    final String raw = (defaultContentLanguage ?? '').trim();
    if (raw.isEmpty) return 'ja';
    final String primary = raw.split(RegExp(r'[-_]')).first.toLowerCase();
    if (primary.isNotEmpty && availableLanguages.containsKey(primary)) {
      return primary;
    }
    return 'ja';
  }

  /// Catalog for learning [learningLang] with glosses in [glossLang].
  ///
  /// 日语沿用完整人工目录（行为与 [catalogForLang] 完全一致）；其余学习语言
  /// 动态生成 wty 双语（学习语言→释义语言，另附→英语兜底）+ 单语条目。
  static List<RecommendedDictionary> catalogForLearningLang({
    required String learningLang,
    required String glossLang,
  }) {
    if (learningLang == 'ja') return catalogForLang(glossLang);
    final List<RecommendedDictionary> result = [];
    void add(RecommendedDictionary? d) {
      if (d == null) return;
      if (result.any((e) => e.matchPrefix == d.matchPrefix)) return;
      result.add(d);
    }

    if (glossLang != learningLang) {
      add(wtyPairDict(srcLang: learningLang, tgtLang: glossLang));
    }
    if (glossLang != 'en' && learningLang != 'en') {
      add(wtyPairDict(srcLang: learningLang, tgtLang: 'en'));
    }
    add(wtyPairDict(srcLang: learningLang, tgtLang: learningLang));
    return result;
  }

  /// Pre-checked indices for the learning-language catalog.
  ///
  /// 日语委托 [defaultSelectionForLang]；其余学习语言默认勾选第一个双语条目
  /// （学习语言→释义语言，缺对时是→英语兜底），没有双语时勾单语。
  static Set<int> defaultSelectionForLearningLang({
    required String learningLang,
    required String glossLang,
    required List<RecommendedDictionary> workingCatalog,
  }) {
    if (learningLang == 'ja') {
      return defaultSelectionForLang(glossLang, workingCatalog);
    }
    for (int i = 0; i < workingCatalog.length; i++) {
      if (workingCatalog[i].category == DictionaryCategory.bilingual) {
        return {i};
      }
    }
    for (int i = 0; i < workingCatalog.length; i++) {
      if (workingCatalog[i].category == DictionaryCategory.monolingual) {
        return {i};
      }
    }
    return {};
  }

  /// Groups [items] by category.
  static Map<DictionaryCategory, List<RecommendedDictionary>> byCategoryFrom(
    List<RecommendedDictionary> items,
  ) {
    final Map<DictionaryCategory, List<RecommendedDictionary>> map = {};
    for (final DictionaryCategory cat in DictionaryCategory.values) {
      final List<RecommendedDictionary> catItems = items
          .where((d) => d.category == cat)
          .toList();
      if (catItems.isNotEmpty) map[cat] = catItems;
    }
    return map;
  }

  static const List<RecommendedDictionary> catalog = [
    // ── JA-EN ──
    RecommendedDictionary(
      name: 'JMdict (English)',
      url: '$_jmdictBase/JMdict_english.zip',
      description: 'Japanese-English dictionary',
      matchPrefix: 'JMdict',
      category: DictionaryCategory.jaEn,
      sizeEstimate: '~22 MB',
      langCode: 'en',
    ),
    RecommendedDictionary(
      name: 'JMdict English + Examples',
      url: '$_jmdictBase/JMdict_english_with_examples.zip',
      description: 'JMdict with Tatoeba example sentences',
      matchPrefix: 'JMdict (English with Examples)',
      category: DictionaryCategory.jaEn,
      sizeEstimate: '~35 MB',
      langCode: 'en',
    ),
    RecommendedDictionary(
      name: 'Jitendex',
      url:
          'https://github.com/stephenmk/stephenmk.github.io/releases/latest/download/jitendex-yomitan.zip',
      description: 'Free JA-EN dictionary, rich formatting',
      matchPrefix: 'Jitendex',
      category: DictionaryCategory.jaEn,
      sizeEstimate: '~37 MB',
      langCode: 'en',
    ),

    // ── JA-EN (additional) ──
    RecommendedDictionary(
      name: 'Wiktionary JA-EN',
      url: '$_wtyBase/ja/en/wty-ja-en.zip',
      description: 'Wiktionary-based JA-EN dictionary',
      matchPrefix: 'wty-ja-en',
      category: DictionaryCategory.jaEn,
      sizeEstimate: '~15 MB',
      langCode: 'en',
    ),

    // ── JA-JA ──
    RecommendedDictionary(
      name: 'Wiktionary JA-JA',
      url: '$_wtyBase/ja/ja/wty-ja-ja.zip',
      description: '日本語版ウィクショナリー — 無料の国語辞典型リソース',
      matchPrefix: 'wty-ja-ja',
      category: DictionaryCategory.jaJa,
      sizeEstimate: '~13 MB',
      langCode: 'ja',
    ),
    RecommendedDictionary(
      name: 'Pixiv百科事典',
      url: '$_marvBase/%5BMonolingual%5D%20Pixiv.zip',
      description: '百科事典 — ポップカルチャー用語',
      matchPrefix: 'Pixiv',
      category: DictionaryCategory.jaJa,
      sizeEstimate: '~30 MB',
      langCode: 'ja',
    ),
    RecommendedDictionary(
      name: 'Nico-Pixiv百科事典',
      url: '$_marvBase/%5BOther%5D%20Nico-Pixiv.zip',
      description: '百科事典 — ニコニコ+ピクシブ',
      matchPrefix: 'Nico-Pixiv',
      category: DictionaryCategory.jaJa,
      sizeEstimate: '~55 MB',
      langCode: 'ja',
    ),
    RecommendedDictionary(
      name: '複合語起源',
      url:
          '$_marvBase/%5BOther%5D%20%E8%A4%87%E5%90%88%E8%AA%9E%E8%B5%B7%E6%BA%90.zip',
      description: '語源辞典 — 複合語の語源',
      matchPrefix: '複合語起源',
      category: DictionaryCategory.jaJa,
      sizeEstimate: '~3 MB',
      langCode: 'ja',
    ),
    RecommendedDictionary(
      name: 'surasura',
      url: '$_marvBase/%5BMonolingual%5D%20surasura.zip',
      description: '読解補助 — すらすら読解',
      matchPrefix: 'surasura',
      category: DictionaryCategory.jaJa,
      sizeEstimate: '~2 MB',
      langCode: 'ja',
    ),

    // ── JA-Other languages ──
    RecommendedDictionary(
      name: 'JMdict (Dutch)',
      url: '$_jmdictBase/JMdict_dutch.zip',
      description: 'Japans-Nederlands woordenboek',
      matchPrefix: 'JMdict (Dutch)',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~15 MB',
      langCode: 'nl',
    ),
    RecommendedDictionary(
      name: 'JMdict (French)',
      url: '$_jmdictBase/JMdict_french.zip',
      description: 'Dictionnaire japonais-français',
      matchPrefix: 'JMdict (French)',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~15 MB',
      langCode: 'fr',
    ),
    RecommendedDictionary(
      name: 'JMdict (German)',
      url: '$_jmdictBase/JMdict_german.zip',
      description: 'Japanisch-Deutsches Wörterbuch',
      matchPrefix: 'JMdict (German)',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~15 MB',
      langCode: 'de',
    ),
    RecommendedDictionary(
      name: 'JMdict (Hungarian)',
      url: '$_jmdictBase/JMdict_hungarian.zip',
      description: 'Japán-magyar szótár',
      matchPrefix: 'JMdict (Hungarian)',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~15 MB',
      langCode: 'hu',
    ),
    RecommendedDictionary(
      name: 'JMdict (Russian)',
      url: '$_jmdictBase/JMdict_russian.zip',
      description: 'Японско-русский словарь',
      matchPrefix: 'JMdict (Russian)',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~15 MB',
      langCode: 'ru',
    ),
    RecommendedDictionary(
      name: 'JMdict (Slovenian)',
      url: '$_jmdictBase/JMdict_slovenian.zip',
      description: 'Japonsko-slovenski slovar',
      matchPrefix: 'JMdict (Slovenian)',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~15 MB',
      langCode: 'sl',
    ),
    RecommendedDictionary(
      name: 'JMdict (Spanish)',
      url: '$_jmdictBase/JMdict_spanish.zip',
      description: 'Diccionario japonés-español',
      matchPrefix: 'JMdict (Spanish)',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~15 MB',
      langCode: 'es',
    ),
    RecommendedDictionary(
      name: 'JMdict (Swedish)',
      url: '$_jmdictBase/JMdict_swedish.zip',
      description: 'Japanskt-svenskt lexikon',
      matchPrefix: 'JMdict (Swedish)',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~15 MB',
      langCode: 'sv',
    ),
    RecommendedDictionary(
      name: 'Wiktionary JA-ZH (中文)',
      url: '$_wtyBase/ja/zh/wty-ja-zh.zip',
      description: '维基词典 日中词典',
      matchPrefix: 'wty-ja-zh',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~10 MB',
      langCode: 'zh',
    ),
    RecommendedDictionary(
      name: 'Wiktionary JA-KO (한국어)',
      url: '$_wtyBase/ja/ko/wty-ja-ko.zip',
      description: '위키낱말사전 일한사전',
      matchPrefix: 'wty-ja-ko',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~10 MB',
      langCode: 'ko',
    ),
    RecommendedDictionary(
      name: 'Wiktionary JA-IT (Italiano)',
      url: '$_wtyBase/ja/it/wty-ja-it.zip',
      description: 'Dizionario giapponese-italiano da Wiktionary',
      matchPrefix: 'wty-ja-it',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~10 MB',
      langCode: 'it',
    ),
    RecommendedDictionary(
      name: 'Wiktionary JA-PT (Português)',
      url: '$_wtyBase/ja/pt/wty-ja-pt.zip',
      description: 'Dicionário japonês-português do Wiktionary',
      matchPrefix: 'wty-ja-pt',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~10 MB',
      langCode: 'pt',
    ),
    RecommendedDictionary(
      name: 'Wiktionary JA-VI (Tiếng Việt)',
      url: '$_wtyBase/ja/vi/wty-ja-vi.zip',
      description: 'Từ điển Nhật-Việt từ Wiktionary',
      matchPrefix: 'wty-ja-vi',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~10 MB',
      langCode: 'vi',
    ),
    RecommendedDictionary(
      name: 'Wiktionary JA-TH (ไทย)',
      url: '$_wtyBase/ja/th/wty-ja-th.zip',
      description: 'พจนานุกรมญี่ปุ่น-ไทย จาก Wiktionary',
      matchPrefix: 'wty-ja-th',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~10 MB',
      langCode: 'th',
    ),
    RecommendedDictionary(
      name: 'Wiktionary JA-ID (Indonesia)',
      url: '$_wtyBase/ja/id/wty-ja-id.zip',
      description: 'Kamus Jepang-Indonesia dari Wiktionary',
      matchPrefix: 'wty-ja-id',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~10 MB',
      langCode: 'id',
    ),
    RecommendedDictionary(
      name: 'Wiktionary JA-PL (Polski)',
      url: '$_wtyBase/ja/pl/wty-ja-pl.zip',
      description: 'Słownik japońsko-polski z Wiktionary',
      matchPrefix: 'wty-ja-pl',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~10 MB',
      langCode: 'pl',
    ),
    RecommendedDictionary(
      name: '日・モ辞典 (Mongolian)',
      url:
          '$_marvBase/%5BJP-Mongolian%5D%20Japanese-Mongolian%20%E6%97%A5%E3%83%BB%E3%83%A2%E8%BE%9E%E5%85%B8%20(No%20Sentences).zip',
      description: 'Японо-монгольский словарь',
      matchPrefix: '日・モ辞典',
      category: DictionaryCategory.jaOther,
      sizeEstimate: '~5 MB',
      langCode: 'mn',
    ),

    // ── Grammar ──
    RecommendedDictionary(
      name: '日本語文型辞典',
      url:
          'https://github.com/HuangAntimony/Nihongo-Bunkei-Jiten/releases/latest/download/Nihongo-Bunkei-Jiten.zip',
      description: 'Japanese grammar patterns — 文法パターン辞典',
      matchPrefix: 'Nihongo-Bunkei-Jiten',
      category: DictionaryCategory.grammar,
      sizeEstimate: '~5 MB',
    ),

    // ── Kanji ──
    RecommendedDictionary(
      name: 'KANJIDIC (English)',
      url: '$_jmdictBase/KANJIDIC_english.zip',
      description: 'Kanji readings & meanings (EN)',
      matchPrefix: 'KANJIDIC (English)',
      category: DictionaryCategory.kanji,
      sizeEstimate: '~5 MB',
      langCode: 'en',
    ),
    RecommendedDictionary(
      name: 'KANJIDIC (French)',
      url: '$_jmdictBase/KANJIDIC_french.zip',
      description: 'Lectures & significations des kanji (FR)',
      matchPrefix: 'KANJIDIC (French)',
      category: DictionaryCategory.kanji,
      sizeEstimate: '~5 MB',
      langCode: 'fr',
    ),
    RecommendedDictionary(
      name: 'KANJIDIC (Portuguese)',
      url: '$_jmdictBase/KANJIDIC_portuguese.zip',
      description: 'Leituras & significados de kanji (PT)',
      matchPrefix: 'KANJIDIC (Portuguese)',
      category: DictionaryCategory.kanji,
      sizeEstimate: '~5 MB',
      langCode: 'pt',
    ),
    RecommendedDictionary(
      name: 'KANJIDIC (Spanish)',
      url: '$_jmdictBase/KANJIDIC_spanish.zip',
      description: 'Lecturas & significados de kanji (ES)',
      matchPrefix: 'KANJIDIC (Spanish)',
      category: DictionaryCategory.kanji,
      sizeEstimate: '~5 MB',
      langCode: 'es',
    ),
    RecommendedDictionary(
      name: 'TheKanjiMap',
      url: '$_marvBase/%5BKanji%5D%20TheKanjiMap.zip',
      description: 'Kanji decomposition & components',
      matchPrefix: 'TheKanjiMap',
      category: DictionaryCategory.kanji,
      sizeEstimate: '~1 MB',
    ),
    RecommendedDictionary(
      name: 'Wiktionary Kanji',
      url: '$_marvBase/%5BKanji%5D%20Wiktionary.zip',
      description: 'Kanji from Wiktionary',
      matchPrefix: 'Wiktionary Kanji',
      category: DictionaryCategory.kanji,
      sizeEstimate: '~4 MB',
    ),

    // ── Frequency ──
    RecommendedDictionary(
      name: 'JPDB Frequency',
      url:
          'https://github.com/MarvNC/jpdb-freq-list/releases/download/2022-05-09/Freq.JPDB_2022-05-10T03_27_02.930Z.zip',
      description: 'Word frequency from jpdb.io',
      matchPrefix: 'JPDB Frequency',
      category: DictionaryCategory.frequency,
      sizeEstimate: '~1 MB',
    ),
    RecommendedDictionary(
      name: 'BCCWJ Frequency',
      url: '$_kuuuubeBase/BCCWJ_SUW_LUW_combined.zip',
      description: 'Balanced Corpus of Contemporary Written Japanese',
      matchPrefix: 'BCCWJ',
      category: DictionaryCategory.frequency,
      sizeEstimate: '~1 MB',
    ),
    RecommendedDictionary(
      name: 'Aozora Bunko Frequency',
      url: '$_marvBase/%5BFreq%5D%20Aozora%20Bunko.zip',
      description: 'Frequency from 青空文庫 (classic literature)',
      matchPrefix: 'Aozora',
      category: DictionaryCategory.frequency,
      sizeEstimate: '~1 MB',
    ),
    RecommendedDictionary(
      name: 'JPDB Kanji Frequency',
      url: '$_marvBase/%5BKanji%20Frequency%5D%20JPDB%20Kanji.zip',
      description: 'Kanji frequency from jpdb.io',
      matchPrefix: 'JPDB Kanji',
      category: DictionaryCategory.frequency,
      sizeEstimate: '~1 MB',
    ),
    RecommendedDictionary(
      name: 'Innocent Corpus Kanji Freq',
      url: '$_marvBase/%5BKanji%20Frequency%5D%20Innocent%20Corpus%20Kanji.zip',
      description: 'Kanji frequency from novels',
      matchPrefix: 'Innocent',
      category: DictionaryCategory.frequency,
      sizeEstimate: '~1 MB',
    ),
    RecommendedDictionary(
      name: 'Wikipedia Kanji Frequency',
      url: '$_marvBase/%5BKanji%20Frequency%5D%20Wikipedia.zip',
      description: 'Kanji frequency from Wikipedia',
      matchPrefix: 'Wikipedia',
      category: DictionaryCategory.frequency,
      sizeEstimate: '~1 MB',
    ),
    RecommendedDictionary(
      name: 'H Frequency',
      url: '$_kuuuubeBase/H_Freq.zip',
      description: 'Word frequency from voice work scripts',
      matchPrefix: 'H Freq',
      category: DictionaryCategory.frequency,
      sizeEstimate: '~1 MB',
    ),

    // ── Names ──
    RecommendedDictionary(
      name: 'JMnedict',
      url: '$_jmdictBase/JMnedict.zip',
      description: 'Japanese proper names (人名・地名)',
      matchPrefix: 'JMnedict',
      category: DictionaryCategory.names,
      sizeEstimate: '~12 MB',
    ),

    // ── Supplementary ──
    RecommendedDictionary(
      name: 'JMdict Forms',
      url: '$_jmdictBase/JMdict_forms.zip',
      description: 'Word forms for conjugation lookup',
      matchPrefix: 'JMdict Forms',
      category: DictionaryCategory.supplementary,
      sizeEstimate: '~5 MB',
    ),
    RecommendedDictionary(
      name: '字体 (Jitai)',
      url: '$_marvBase/%5BKanji%5D%20jitai.zip',
      description: 'Kanji font variant info',
      matchPrefix: 'jitai',
      category: DictionaryCategory.supplementary,
      sizeEstimate: '~1 MB',
    ),
    RecommendedDictionary(
      name: 'mozc Kanji Variants',
      url: '$_marvBase/%5BKanji%5D%20mozc%20Kanji%20Variants.zip',
      description: 'Kanji variant forms (異体字)',
      matchPrefix: 'mozc',
      category: DictionaryCategory.supplementary,
      sizeEstimate: '~1 MB',
    ),
  ];

  static Map<DictionaryCategory, List<RecommendedDictionary>> get byCategory =>
      byCategoryFrom(catalog);

  /// Returns indices into [catalog] that should be pre-checked for a locale.
  static Set<int> defaultSelectionFor(Locale locale) =>
      defaultSelectionForLang(locale.languageCode, catalog);

  /// Returns pre-checked indices for [lang] within [workingCatalog].
  static Set<int> defaultSelectionForLang(
    String lang,
    List<RecommendedDictionary> workingCatalog,
  ) {
    final Set<int> selected = {};

    for (int i = 0; i < workingCatalog.length; i++) {
      if (workingCatalog[i].matchPrefix == 'JPDB Frequency') {
        selected.add(i);
        break;
      }
    }

    if (lang == 'ja') {
      for (int i = 0; i < workingCatalog.length; i++) {
        if (workingCatalog[i].matchPrefix == 'wty-ja-ja') {
          selected.add(i);
        }
      }
      return selected;
    }

    bool foundMatch = false;
    for (int i = 0; i < workingCatalog.length; i++) {
      final RecommendedDictionary d = workingCatalog[i];
      if (d.langCode == lang &&
          d.name.startsWith('JMdict') &&
          d.category != DictionaryCategory.jaEn) {
        selected.add(i);
        foundMatch = true;
        break;
      }
    }

    for (int i = 0; i < workingCatalog.length; i++) {
      if (workingCatalog[i].name == 'JMdict (English)') {
        selected.add(i);
        break;
      }
    }

    if (!foundMatch && lang != 'en') {
      final String wtyPrefix = _wtyArchiveSpec('ja', lang).stem;
      for (int i = 0; i < workingCatalog.length; i++) {
        if (workingCatalog[i].matchPrefix == wtyPrefix) {
          selected.add(i);
          foundMatch = true;
          break;
        }
      }
    }

    if (!foundMatch) {
      for (int i = 0; i < workingCatalog.length; i++) {
        final RecommendedDictionary d = workingCatalog[i];
        if (d.langCode == lang &&
            d.category == DictionaryCategory.jaOther &&
            !d.name.startsWith('JMdict')) {
          selected.add(i);
          break;
        }
      }
    }

    return selected;
  }

  /// 下载 [url] 到 [tempDir]。[progressNotifier] 收 0..1 的比例（供进度条），
  /// [onBytes] 收原始字节数（供「x / y MB」这类可归因文案，BUG-1493）——服务器不给
  /// `Content-Length` 时 `total` 为 -1，调用方据此退化成只显示已收字节。
  ///
  /// BUG-2188：按 [dictionaryDownloadCandidates] 逐个候选尝试。只有**传输层**失败
  /// （连不上 / 超时 / 连接被拒，见 [isDictionaryTransportFailure]）才换下一个候选；
  /// 服务器已答复的 404/403 与用户取消都立即停。全部候选失败时抛
  /// [DictionaryDownloadException]，它带着归因、原址与试过的地址——调用方因此能给出
  /// 人话原因，而不是把 `DioError [connection ...` 甩给用户。
  ///
  /// [handoffPayload] 非 null = 本次下载跨进程可接管（BUG-3887 续）：每个候选都带着
  /// [DictionaryDownloadHandoff] 交给传输，进程死后下一个进程经
  /// [dictionaryDownloadRecovery] + [resume] 接着下，下完按 payload 导入。
  static Future<File> download({
    required String url,
    required Directory tempDir,
    required ValueNotifier<double> progressNotifier,
    CancelToken? cancelToken,
    void Function(int received, int total)? onBytes,
    Map<String, Object?>? handoffPayload,
  }) async {
    if (!tempDir.existsSync()) {
      tempDir.createSync(recursive: true);
    }

    // 落盘文件名恒取自**原址**：镜像候选是「前缀 + 原址」，路径尾段虽然相同，但让
    // 产物名字随候选变化只会让后续导入路径难以复现。
    final String fileName = dictionaryDownloadFileName(url);
    final String destPath = path.join(tempDir.path, fileName);
    if (!path.isWithin(tempDir.path, destPath)) {
      throw FormatException('download file name escapes tempDir', url);
    }
    final List<String> candidates = dictionaryDownloadCandidates(url);
    return _downloadCandidates(
      url: url,
      candidates: candidates,
      startIndex: 0,
      destPath: destPath,
      progressNotifier: progressNotifier,
      cancelToken: cancelToken,
      onBytes: onBytes,
      handoff: handoffPayload == null
          ? null
          : DictionaryDownloadHandoff(
              url: url,
              candidates: candidates,
              candidateIndex: 0,
              destPath: destPath,
              payload: handoffPayload,
            ),
    );
  }

  /// 接着上一个进程的下载往下走（BUG-3887 续）：先等 [adopted] 本身（在途的接上、已
  /// 交付的直接拿文件），它若以**传输层**失败结束，就按持久化的候选序列从下一个候选
  /// 继续——与 [download] 同一个候选循环、同一份失败归因，只是起点不在第一个候选。
  static Future<File> resume({
    required AdoptedDictionaryDownload adopted,
    required ValueNotifier<double> progressNotifier,
    CancelToken? cancelToken,
    void Function(int received, int total)? onBytes,
  }) {
    final DictionaryDownloadHandoff handoff = adopted.handoff;
    final Directory parent = File(handoff.destPath).parent;
    if (!parent.existsSync()) parent.createSync(recursive: true);
    return _downloadCandidates(
      url: handoff.url,
      candidates: handoff.candidates,
      startIndex: handoff.candidateIndex,
      destPath: handoff.destPath,
      progressNotifier: progressNotifier,
      cancelToken: cancelToken,
      onBytes: onBytes,
      handoff: handoff,
      firstAttempt: adopted.wait,
    );
  }

  /// [download] / [resume] 共用的候选循环：从 [startIndex] 起逐个候选试。
  /// [firstAttempt] 非 null 时第一跳不新发传输而是等它（接管的在途任务）。
  static Future<File> _downloadCandidates({
    required String url,
    required List<String> candidates,
    required int startIndex,
    required String destPath,
    required ValueNotifier<double> progressNotifier,
    required CancelToken? cancelToken,
    required void Function(int received, int total)? onBytes,
    required DictionaryDownloadHandoff? handoff,
    Future<void> Function({
      required void Function(int received, int total) onReceiveProgress,
      CancelToken? cancelToken,
    })?
    firstAttempt,
  }) async {
    // 续传时前面的候选已在上一个进程里试过，归因里照样列出来。
    final List<String> attempted = candidates.sublist(0, startIndex);

    Object? lastError;
    void onReceiveProgress(int received, int total) {
      if (total > 0) {
        progressNotifier.value = received / total;
      }
      onBytes?.call(received, total);
    }

    final DictionaryDownloadTransport transport =
        dictionaryDownloadTransport ?? dioDictionaryDownloadTransport;
    for (int i = startIndex; i < candidates.length; i++) {
      final String candidate = candidates[i];
      attempted.add(candidate);
      try {
        if (i == startIndex && firstAttempt != null) {
          await firstAttempt(
            onReceiveProgress: onReceiveProgress,
            cancelToken: cancelToken,
          );
        } else {
          await transport(
            url: candidate,
            destPath: destPath,
            onReceiveProgress: onReceiveProgress,
            cancelToken: cancelToken,
            handoff: handoff?.atCandidate(i),
          );
        }
        return File(destPath);
      } catch (e) {
        lastError = e;
        // 上一跳可能已经写了半个文件；不删掉的话下一个候选的 `dio.download` 会在
        // 同一路径上继续写，产出一个前半段来自 A、后半段来自 B 的坏包。
        final File partial = File(destPath);
        if (partial.existsSync()) {
          try {
            partial.deleteSync();
          } catch (_) {
            // 删不掉不该盖住真正的下载失败；下一跳的 download 会覆盖写。
          }
        }
        // 取消**原样抛出**，绝不包进 [DictionaryDownloadException]：全仓的
        // `DictionaryDownloadController.isCancellation` 按 `DioError.type == cancel`
        // 判「取消不是失败」，一旦包起来，用户点取消会被记成一条下载失败。
        if (classifyDictionaryDownloadFailure(e) ==
            DictionaryDownloadFailureKind.cancelled) {
          rethrow;
        }
        if (!isDictionaryTransportFailure(e)) break;
        // 进度条归零，否则下一个候选从上一跳的比例开始往回跳。
        progressNotifier.value = 0;
      }
    }

    throw DictionaryDownloadException(
      url: url,
      attemptedUrls: attempted,
      cause: lastError ?? StateError('no download candidate for $url'),
    );
  }
}
