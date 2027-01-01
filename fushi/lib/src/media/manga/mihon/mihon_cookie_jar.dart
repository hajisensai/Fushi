import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:fushi/src/media/manga/cookie/manga_cookie_jar.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// 请求体里装登录态的字段（sidecar 的 `HostSession`）。
///
/// **为什么在请求体而不在请求头**（BUG-7057）：登录态多大由站点决定，而 sidecar 的
/// NanoHTTPD 把「请求行 + 全部请求头」塞进一个固定 8 KB 缓冲。B 站登录后整站 cookie
/// 编出来 13 KB，于是每次调用在进任何 handler 之前就失败，源整个不可用。请求体按
/// Content-Length 读，没有这条上限。
///
/// **为什么不用标准的 `Cookie:` 头**：扁平 `name=value` 串丢掉 domain / path /
/// secure / hostOnly / 过期时刻，okhttp 的 jar 又把后两位算进 cookie 身份，注进去的
/// 条目会与站点自己写的同名条目并存，取首值的服务端拿到作废的那个。
const String kMihonHostSessionField = 'hostSession';

/// [kMihonHostSessionField] 的内容：源站的 [cookies] 与只凭浏览器 UA 放行的 [passes]。
///
/// 有放行 cookie 时 UA 随那条 cookie 走；没有 cookie 的放行无处可挂，所以单独一份。
/// 两份都是 base64(UTF-8 JSON 数组)，与回传的 [kMihonSetCookieHeader] 同一套编解码。
/// 都没有时返回 null（不带这个字段）。
Map<String, Object?>? encodeMihonHostSession({
  required List<MangaCookie> cookies,
  required List<MangaBrowserPass> passes,
}) {
  if (cookies.isEmpty && passes.isEmpty) return null;
  return <String, Object?>{
    if (cookies.isNotEmpty) 'cookies': encodeMihonCookieWire(cookies),
    if (passes.isNotEmpty) 'browserPasses': encodeMihonBrowserPassWire(passes),
  };
}

String encodeMihonBrowserPassWire(List<MangaBrowserPass> passes) =>
    base64Encode(
      utf8.encode(
        jsonEncode(<Map<String, Object?>>[
          for (final MangaBrowserPass pass in passes)
            <String, Object?>{'host': pass.host, 'userAgent': pass.userAgent},
        ]),
      ),
    );

/// sidecar → 宿主：本次调用后该源 jar 里的 cookie（会话续期 / 轮转 token）。
///
/// 头名小写：`package:http` 的 `Response.headers` 键一律小写化，直接用小写常量
/// 查表，省掉一层大小写归一。
const String kMihonSetCookieHeader = 'x-fushi-set-cookie';

/// 两个方向共用的载荷编解码：**base64(UTF-8 JSON 数组)**。
///
/// 为什么套一层 base64：HTTP 头值只保证 ASCII 且不能含换行，而 cookie 值里出现
/// 非 ASCII、逗号、分号都是合法的（日站的会话 cookie 常带 URL 编码外的原始字节）。
/// 裸放 JSON 会被 NanoHTTPD 与 `package:http` 的头解析在中途截断或按逗号拆成多值
/// ——那种损坏是静默的，只表现为「登录态偶尔失效」。
List<MangaCookie> decodeMihonCookieWire(String raw) {
  try {
    final Object? decoded = jsonDecode(utf8.decode(base64Decode(raw)));
    if (decoded is! List<Object?>) return const <MangaCookie>[];
    return decoded
        .whereType<Map<Object?, Object?>>()
        .map(
          (Map<Object?, Object?> item) =>
              MangaCookie.fromJson(item.cast<String, Object?>()),
        )
        .where((MangaCookie cookie) => cookie.isValid)
        .toList(growable: false);
  } on FormatException {
    // 坏载荷 = 这一轮没有 cookie 更新。宿主手上的旧值继续用，不该因为一个头
    // 解不开就把整次源调用判失败。
    return const <MangaCookie>[];
  }
}

String encodeMihonCookieWire(List<MangaCookie> cookies) => base64Encode(
  utf8.encode(
    jsonEncode(cookies.map((MangaCookie cookie) => cookie.toJson()).toList()),
  ),
);

/// Mihon 扩展的登录态真值（BUG-2425）。
///
/// **为什么必须由宿主持有**：桌面 sidecar 里有三份互不相通的 cookie 存储——
/// okhttp 的 `MemoryCookieJar`、`java.net.InMemoryCookieStore`（`Main.kt` 装的）、
/// 以及 CEF 内部的——三份**全在子进程内存里**，`DesktopMihonRuntime._restart()`
/// （`invalidateExtensions` / `clearSourceData` 都会触发）一来就清空。结果是登录态
/// 在桌面端没有所有者：无处持久，也无从建立，需要登录的源永远锁着。
///
/// 修法不是再加第四份存储，而是**让宿主成为唯一所有者**：真值落在这个文件里，
/// sidecar 的 jar 退化成易失缓存，每次调用由 `DesktopMihonRuntime` 随请求体的
/// [kMihonHostSessionField] 重新注入。
///
/// Android 不用这条路：那边系统级 `CookieManager` 本来就是唯一所有者，
/// `AndroidCookieJar` 直接读它。
///
/// 只存 Mihon 源站的 cookie，设备本地、不进同步/备份。
class MihonCookieJar extends MangaCookieJar {
  MihonCookieJar(super.file, {super.clock});

  MihonCookieJar.lazy(super.resolveFile, {super.clock}) : super.lazy();

  /// 进程级共享实例，落在 Mihon sidecar 数据目录旁的 `cookies.json`。
  ///
  /// 路径与 `OnlineSourcesHost.mihonManager` 传给 sidecar 的 root 一致：那里用的是
  /// `databaseDirectory/mihon`，而 `databaseDirectory` 就是 `AppPaths.supportRoot`
  /// （`app_model.dart` 的 `_databaseDirectory = _appPaths.supportRoot`）。
  static MihonCookieJar get shared =>
      _shared ??= MihonCookieJar.lazy(_sharedFile);
  static MihonCookieJar? _shared;

  /// 测试替换共享实例。
  static set shared(MihonCookieJar? value) => _shared = value;

  static Future<File> _sharedFile() async {
    final Directory supportRoot = await AppPaths.supportRootDirectory();
    return File(
      p.join(AppStorageArea.mihon.pathUnder(supportRoot.path), 'cookies.json'),
    );
  }
}
