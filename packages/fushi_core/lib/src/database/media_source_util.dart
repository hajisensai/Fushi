// TODO-817 / TODO-1274 网络/本地来源库纯函数工具：路径归一化、默认显示名、
// 来源连接配置编解码。
//
// 🔴 凭据红线：本文件的 config 编解码 **绝不裸存明文密码**。本地来源 config 只在
// iOS 上带一条安全作用域书签（[kSourceConfigIosBookmarkKey]，见下），其余平台恒空；
// 网络来源（SFTP/FTP）的 configJson 只存**非敏感连接参数**（host/port/username/useTls），
// 密码/私钥经 SourceLibraryCredentialStore 以 base64 单独落 Preferences（键
// `media_source_secret_<id>`），绝不进入 configJson。[encodeSourceConfig] 以允许键
// 白名单强制这条红线：即使调用方误传 password/privateKey 也会被丢弃。

import 'dart:convert';

import 'package:fushi_compute/fushi_compute.dart' show foldWidthCodePoint;
import 'package:path/path.dart' as p;

/// 本地来源的传输落库串（`MediaSources.transport`，持久化名冻结）。判「来源是不是本机目录」
/// 一律走 [isLocalSourceTransport]，不在各处手写 `transport == 'local'`。
const String kLocalSourceTransport = 'local';

/// [transport] 是否是本机目录来源。
bool isLocalSourceTransport(String transport) =>
    transport == kLocalSourceTransport;

/// 归一化来源根路径：
/// - 本地（transport=='local'）：统一正斜杠分隔符、去掉末尾斜杠（盘符根如 `C:/` 保留）。
/// - 网络（sftp/ftp/http）：保 scheme 原样，仅去末尾斜杠（不动 scheme 后的 `//`）。
///
/// 纯函数，不触磁盘、不做 I/O；空串原样返回。
String normalizeSourceRootPath(String raw, {required String transport}) {
  if (raw.isEmpty) {
    return raw;
  }
  final bool isLocal = isLocalSourceTransport(transport);
  // 本地统一分隔符为正斜杠；网络保 scheme（含 `://`）。
  String result = isLocal ? raw.replaceAll(r'\', '/') : raw;

  // 去末尾斜杠，但保留：
  // - 盘符根 `C:/` 的尾斜杠（去掉会变成裸盘符 `C:`，语义不同）。
  // - 单个 `/`（POSIX 根）。
  while (result.length > 1 && result.endsWith('/')) {
    final String trimmed = result.substring(0, result.length - 1);
    // 盘符根：trimmed 形如 `C:` → 还原尾斜杠并停。
    if (trimmed.length == 2 && trimmed.endsWith(':')) {
      break;
    }
    result = trimmed;
  }
  return result;
}

/// 音乐曲目路径的比较键（`music_tracks.path_key`，schema v145）：同一个文件不管拼成哪种
/// 写法都得到同一个键。全仓比较曲目 / 音频路径只用这一个函数（扫描落库认旧行、存量迁移、
/// 音乐来源规划），不各写一份。
///
/// 就是宿主平台的 [p.Context.canonicalize]：Windows 上统一分隔符并转小写（文件系统大小写
/// 不敏感），POSIX 只做词法归一。**依赖平台**：键与曲库同在本机生成、只在本机比较
/// （曲目表设备本地、不进备份），迁移回填也跑在同一台设备上；[context] 只给测试锁定
/// 两种平台的口径用。曲目路径恒为绝对路径（相对路径会被拼上当前目录，不该出现）。
String musicTrackPathKey(String path, {p.Context? context}) =>
    (context ?? p.context).canonicalize(path);

/// 路径键（[musicTrackPathKey]）所在目录的前缀：到最后一个分隔符为止、含分隔符。专辑
/// 归组按它认「同一目录」，也拿它当 `path_key` 的区间查询前缀（`[前缀, 前缀末字符 + 1)`
/// 恰好是这个目录下的全部路径键）。根下文件 / 没有分隔符的（远程无目录）返回 null：
/// 无从判断是否同一张盘，不参与归组。
String? musicTrackDirPrefix(String pathKey) {
  final int cut = pathKey.lastIndexOf('/') > pathKey.lastIndexOf(r'\')
      ? pathKey.lastIndexOf('/')
      : pathKey.lastIndexOf(r'\');
  return cut <= 0 ? null : pathKey.substring(0, cut + 1);
}

/// 专辑名 / 艺人名的比较键：与 `native/fushi_music` `uid.rs` 的 `normalize_name` 同一口径
/// ——去首尾空白、连续空白折成一个、全角 ASCII（含全角空格）折成半角、小写。只用来认
/// 「同一个名字的写法差异」，不做模糊匹配。
String musicAlbumNameKey(String name) {
  final StringBuffer out = StringBuffer();
  bool pendingSpace = false;
  for (final int rune in name.trim().runes) {
    final int c = foldWidthCodePoint(rune);
    final String ch = String.fromCharCode(c);
    if (ch.trim().isEmpty) {
      pendingSpace = true;
      continue;
    }
    if (pendingSpace && out.isNotEmpty) out.write(' ');
    pendingSpace = false;
    out.write(ch.toLowerCase());
  }
  return out.toString();
}

/// 取归一化后路径的末段作为默认显示名（文件夹名）。
/// - 末段为空（如根路径）时回退整段。
/// - 纯函数，不触磁盘。
String defaultLabelFromRoot(String rootPath, {required String transport}) {
  final String normalized = normalizeSourceRootPath(
    rootPath,
    transport: transport,
  );
  if (normalized.isEmpty) {
    return normalized;
  }
  final int slash = normalized.lastIndexOf('/');
  if (slash < 0) {
    return normalized;
  }
  final String last = normalized.substring(slash + 1);
  return last.isEmpty ? normalized : last;
}

/// [encodeSourceConfig] / [decodeSourceConfig] 允许持久化到 configJson 的
/// **非敏感**连接参数键。password / privateKey 绝不在此列（凭据红线）。
const Set<String> kSourceConfigAllowedKeys = <String>{
  'host',
  'port',
  'username',
  'useTls',
  // AList / OpenList 站点根（`https://od.example.com`）；非敏感，条目地址由它派生。
  'baseUrl',
  kSourceConfigIosBookmarkKey,
  kSourceConfigOneShotKey,
  kSourceConfigReferenceInPlaceKey,
  kSourceMangaIndexKey,
  kSourceConfigMusicLockedKey,
};

/// 网络漫画只建目录，首次开卷才下载。
const String kSourceMangaIndexKey = 'mangaIndexOnly';

bool sourceIndexesManga(String? json) =>
    decodeSourceConfig(json).flag(kSourceMangaIndexKey) ?? false;

/// 网络漫画**索引占位行**的 `EpubBooks.sourceMetadata`：来源扫描只登记了这一卷，正文
/// 从没下载过。这不是「内容丢失」，占位行也不能被别的同名卷恢复。
///
/// 占位状态依附于来源，只在「行归属一个还在的来源」时成立，由四处写入口共同守住：
/// - 写上：索引扫描插行（`SourceLibraryScanner`）；
/// - 撤掉：正文第一次落位（`writeRestoredBookMetadata`）——之后它就是普通漫画行，内容
///   再丢失按普通行处理；
/// - 来源移除：`FushiDatabase.deleteMediaSource` 同事务结算（没有用户数据的删行，有的
///   撤掉标记、变回普通的内容缺失行）；
/// - 合并导入：来源在本机没有对应行的占位行不搬（`BackupMergeEngine`）。
const String kRemoteMangaIndexMetadata = '{"remoteMangaIndex":1}';

/// 一卷内容不在本机的漫画，打开时能不能向它的来源现取：它是还没下载过的占位行，或者它的
/// 来源开着「仅索引」（下载过、内容后来又丢了）。本地来源永远不取。
bool mangaContentFetchedOnOpen({
  required String? sourceMetadata,
  required String transport,
  required String? sourceConfigJson,
}) =>
    !isLocalSourceTransport(transport) &&
    (sourceMetadata == kRemoteMangaIndexMetadata ||
        sourceIndexesManga(sourceConfigJson));

String? configWithMangaIndex(String? json, bool enabled) =>
    encodeSourceConfig(<String, Object?>{
      ...decodeSourceConfig(json),
      kSourceMangaIndexKey: enabled ? true : null,
    });

/// 书籍来源「引用原地」模式在 configJson 里的键（值为 true；关着时不写这个键）。
///
/// 打开后，扫描给书挂有声书时音频**留在来源文件夹**，库里记原件的绝对路径，不再复制进
/// 数据目录（拍板台 1DaVBFXQEIa）；字幕副本与 EPUB 解包目录仍在数据目录里。只对本地、
/// 非 iOS 书签来源生效（判据 [sourceReferencesAudioInPlace]）——网络来源的音频不在本机，
/// 书签的访问窗口只撑一次扫描。
const String kSourceConfigReferenceInPlaceKey = 'referenceInPlace';

/// configJson 里是否打开了「引用原地」（没有 / 不是布尔 = 关）。
bool sourceReferenceInPlaceFromConfig(String? configJson) =>
    decodeSourceConfig(configJson).flag(kSourceConfigReferenceInPlaceKey) ??
    false;

/// 把「引用原地」开关写进 configJson，其余已有键原样保留；关掉时删掉这个键。
String? configWithSourceReferenceInPlace(String? configJson, bool enabled) =>
    encodeSourceConfig(<String, Object?>{
      ...decodeSourceConfig(configJson),
      kSourceConfigReferenceInPlaceKey: enabled ? true : null,
    });

/// 这个来源的有声书音频是否引用原件（唯一判据，扫描与来源页共用）：开关开着、本地
/// 传输、没有 iOS 安全作用域书签。
bool sourceReferencesAudioInPlace({
  required String transport,
  required String? configJson,
}) =>
    transport == 'local' &&
    sourceReferenceInPlaceFromConfig(configJson) &&
    sourceBookmarkFromConfig(configJson) == null;

/// 音乐来源的本机锁定策略。书签更新时必须一并保留。
const String kSourceConfigMusicLockedKey = 'musicLocked';

/// 「导入文件夹（仅此一次）」的临时来源行在 configJson 里的标记键（值恒为 true）。
///
/// 临时行是一条普通来源行，扫完由 `finally` 删；进程在扫描中途被杀时它会留成一条
/// 用户没加过的常驻来源。带上这个标记，下一次进程就能认出并清掉。进白名单是因为
/// iOS 上刷新书签会把整份 configJson 经 [encodeSourceConfig] 重写一遍，不在白名单
/// 里的键会被丢掉。
const String kSourceConfigOneShotKey = 'oneShot';

/// iOS 本地来源的安全作用域书签（`URL.bookmarkData()` 的 base64）所在的 configJson 键。
///
/// 为什么能进 configJson（凭据红线不变）：书签不是口令——它只是「用户在系统文件
/// 选择器里亲手选过这个文件夹」这件事的凭证，只对**本 app、本设备**有效，换设备 /
/// 卸载重装即失效，用户删掉文件夹或撤销授权也失效；泄露出去别的进程用不了。所以它
/// 与 host/port 同属「来源怎么连」的非敏感参数，而**不**与密码 / 私钥混放（那两样
/// 仍只在 SourceLibraryCredentialStore）。iOS 上没有它，沙盒外文件夹 `dart:io` 一个
/// 字节都读不到（BUG-2786）；其它平台从不写这个键。
const String kSourceConfigIosBookmarkKey = 'iosBookmark';

/// 取 configJson 里的 iOS 安全作用域书签；没有 / 空串 / 非字符串 → null。
String? sourceBookmarkFromConfig(String? configJson) {
  final Object? value = decodeSourceConfig(
    configJson,
  )[kSourceConfigIosBookmarkKey];
  return value is String && value.isNotEmpty ? value : null;
}

/// 把 [bookmark] 写进（或替换）configJson 里的书签键，其余已有键原样保留；
/// 结果仍经 [encodeSourceConfig] 的白名单。
String? configWithSourceBookmark(String? configJson, String bookmark) =>
    encodeSourceConfig(<String, Object?>{
      ...decodeSourceConfig(configJson),
      kSourceConfigIosBookmarkKey: bookmark,
    });

/// 把来源连接参数编码为 configJson 字符串。
///
/// 🔴 凭据红线：只保留 [kSourceConfigAllowedKeys] 中的非敏感键；任何
/// password/privateKey/未知键都被丢弃，绝不写入 configJson。空配置（本地来源或
/// 无可持久化字段）返回 null。
String? encodeSourceConfig(Map<String, Object?> config) {
  final Map<String, Object?> safe = <String, Object?>{};
  for (final MapEntry<String, Object?> entry in config.entries) {
    if (!kSourceConfigAllowedKeys.contains(entry.key)) {
      continue; // 丢弃敏感/未知键（凭据红线）。
    }
    if (entry.value == null) {
      continue;
    }
    safe[entry.key] = entry.value;
  }
  if (safe.isEmpty) {
    return null; // 本地来源 / 空配置 → NULL。
  }
  return jsonEncode(safe);
}

/// 来源连接参数（configJson 解码后的键值）。值的形状没有担保：旧版本写的、备份导入的、
/// 手改过的 configJson 都可能把 `port` 写成字符串。按类型取值一律走 [string] /
/// [integer] / [flag]——形状不符当没填，不在调用点 `as`（不可信数据上的强转会以
/// `TypeError` 穿过 `on Exception` 边界，BUG-5657）。仍是一张 `Map`，透传 / 展开照旧。
extension type const SourceConfig(Map<String, Object?> _values)
    implements Map<String, Object?> {
  /// [key] 的字符串值；没填或不是字符串 = null。
  String? string(String key) {
    final Object? v = _values[key];
    return v is String ? v : null;
  }

  /// [key] 的整数值（JSON 数字取整）；没填或不是数字 = null。
  int? integer(String key) {
    final Object? v = _values[key];
    return v is num ? v.toInt() : null;
  }

  /// [key] 的布尔值；没填或不是布尔 = null。
  bool? flag(String key) {
    final Object? v = _values[key];
    return v is bool ? v : null;
  }
}

/// 把 configJson 字符串解码为来源连接参数（[SourceConfig]）。
///
/// null / 空串 / 非法 JSON / 非对象顶层都回退空表。
SourceConfig decodeSourceConfig(String? configJson) {
  if (configJson == null || configJson.isEmpty) {
    return SourceConfig(<String, Object?>{});
  }
  try {
    final Object? decoded = jsonDecode(configJson);
    if (decoded is Map) {
      return SourceConfig(
        decoded.map<String, Object?>(
          (Object? key, Object? value) =>
              MapEntry<String, Object?>(key.toString(), value),
        ),
      );
    }
  } on FormatException {
    // 非法 JSON：回退空表。
  }
  return SourceConfig(<String, Object?>{});
}
