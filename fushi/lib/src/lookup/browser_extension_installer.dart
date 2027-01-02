import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:crypto/crypto.dart' show sha256;
import 'package:external_path/external_path.dart';
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter/services.dart' show AssetManifest, ByteData, rootBundle;
import 'package:path/path.dart' as p;
import 'package:fushi/src/lookup/browser_extension_copy.dart';
import 'package:fushi/src/lookup/browser_extension_crx.dart';
import 'package:fushi/src/startup/test_environment.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/platform_fixed_restore.dart'
    show extensionSigningKeyPending;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/utils/misc/atomic_text_file.dart'
    show
        readAtomicallyWrittenTextFile,
        readAtomicallyWrittenTextFileIfExists,
        writeTextFileAtomically;

/// TODO-1000：浏览器扩展「安装助手」。自建 MV3 扩展没有真·一键（浏览器封了商店外侧载），
/// 助手把随 app 打包的扩展解压到磁盘 + 给出「开发者模式 → 加载已解压 → 粘贴路径」引导。
///
/// TODO-1087：解压时把当前 yomitan-api server 的 host/port/token 写进扩展的
/// `fushi-defaults.js`，于是「加载已解压扩展」后无需用户手填连接信息（自动配置）。

/// 目标浏览器（决定扩展管理页 URL）。**只收 Chromium 系**：内置扩展是 MV3
/// （`background.service_worker` + `sidePanel` / `offscreen` / `tabCapture` 权限 +
/// `world: MAIN` 内容脚本），Firefox / Safari 装不上，把它们的调试页列进引导等于
/// 指一条走不通的路。
///
/// 新增浏览器只需在此加一个值并补 [browserExtensionsPageUrl] 的 case——switch 是
/// 穷尽的，漏写编译期就报错；引导 UI 按 [BrowserKind.values] 遍历渲染，不必跟着改。
enum BrowserKind { chrome, edge, brave, vivaldi, opera }

/// 纯函数：浏览器扩展管理页 URL。用于引导用户打开对应页面（外部窗无法直接导航，
/// 复制给用户粘贴到地址栏）。
String browserExtensionsPageUrl(BrowserKind kind) {
  switch (kind) {
    case BrowserKind.chrome:
      return 'chrome://extensions';
    case BrowserKind.edge:
      return 'edge://extensions';
    case BrowserKind.brave:
      return 'brave://extensions';
    case BrowserKind.vivaldi:
      return 'vivaldi://extensions';
    case BrowserKind.opera:
      return 'opera://extensions';
  }
}

/// 安卓上能装本扩展的浏览器。两家装法不同：Vivaldi 从文件夹加载；Edge 只有 Canary 的
/// 开发者选项给「从 .crx 安装」（微软文档没写，来自第三方实测；正式版 / 测试版没有）。
enum AndroidExtensionBrowser {
  vivaldi('Vivaldi', 'com.vivaldi.browser'),
  edgeCanary('Edge Canary', 'com.microsoft.emmx.canary');

  const AndroidExtensionBrowser(this.displayName, this.packageName);

  /// 品牌名，不翻译。
  final String displayName;
  final String packageName;

  /// 商店地址：先 market://（设备上的应用商店），再 Google Play 网页。
  List<Uri> get listingUris => <Uri>[
    Uri.parse('market://details?id=$packageName'),
    Uri.parse('https://play.google.com/store/apps/details?id=$packageName'),
  ];
}

const String _kBundlePrefix = 'assets/browser_extension/';

/// TODO-1087：扩展要连的 Fushi yomitan-api server 连接信息（自动配置真值）。
/// 由安装助手写进扩展的 `fushi-defaults.js`，扩展默认即用、无需用户手填。
class BrowserExtensionServerConfig {
  const BrowserExtensionServerConfig({
    required this.host,
    required this.port,
    required this.token,
  });

  /// server 监听主机。本机扩展连本机 app，固定环回地址。
  final String host;

  /// server 端口（默认 kFushiApiDefaultPort=19633，用户可在 app 内改）。
  final int port;

  /// 配对 token（yomitan-api key）。空串表示 app 侧未设 token。
  final String token;
}

const String _kDefaultsFileName = 'fushi-defaults.js';

/// 生成扩展 `fushi-defaults.js` 的内容：注入当前 server 真值作为默认。
/// 纯函数，便于测试；host/token 走 JSON 编码避免注入/转义问题。
///
/// BUG-726：[build] 是本次解压的扩展内容指纹（[computeBrowserExtensionFingerprint]）。
/// server 随查词响应下发同一指纹（`extensionBuild`），扩展 background 对比自身
/// `FUSHI_DEFAULTS.build`，不一致即 `chrome.runtime.reload()` 从磁盘拉新——app 升级
/// 后弹窗自动跟上，无需用户重装/手动 reload。null（占位/旧调用）时不写该键。
String buildBrowserExtensionDefaultsJs(
  BrowserExtensionServerConfig config, {
  String? build,
}) {
  final String host = jsonEncode(config.host);
  final String token = jsonEncode(config.token);
  final StringBuffer b = StringBuffer();
  b.writeln('// TODO-1087: written by Fushi install helper on extract.');
  b.writeln('// Priority: chrome.storage.local (manual override) > this file.');
  b.writeln('self.FUSHI_DEFAULTS = {');
  b.writeln('  host: $host,');
  b.writeln('  port: ${config.port},');
  b.writeln('  token: $token,');
  if (build != null) {
    b.writeln('  build: ${jsonEncode(build)},');
  }
  b.writeln('};');
  return b.toString();
}

/// 仅测试用：记录当前 isolate 上执行 [computeBrowserExtensionFingerprintSync] 的次数。
@visibleForTesting
int debugBrowserExtensionFingerprintSyncCallsInCurrentIsolate = 0;

/// BUG-726：扩展内容指纹的同步计算本体。
@visibleForTesting
String computeBrowserExtensionFingerprintSync(Map<String, List<int>> assets) {
  assert(() {
    debugBrowserExtensionFingerprintSyncCallsInCurrentIsolate++;
    return true;
  }());
  final List<String> keys =
      assets.keys.where((String k) => k != _kDefaultsFileName).toList()..sort();
  final BytesBuilder input = BytesBuilder(copy: false);
  for (final String key in keys) {
    input.add(utf8.encode(key));
    input.addByte(0);
    input.add(assets[key]!);
    input.addByte(0);
  }
  return sha256.convert(input.takeBytes()).toString().substring(0, 16);
}

/// BUG-726：扩展内容指纹。对「相对路径 → 字节」的全量 map（排除安装时会被重写的
/// `fushi-defaults.js`）按路径排序后做 sha256，取前 16 hex。经
/// [runIsolateWithRoots] 放到后台 isolate 计算，避免 4+ MB 内置扩展资产在主线程
/// 同步哈希引发无响应（Issue #6307）；同一份内置扩展在任何机器上指纹恒等，内容变
/// （app 升级带来新扩展）指纹必变。
Future<String> computeBrowserExtensionFingerprint(
  Map<String, List<int>> assets,
) => runIsolateWithRoots<String>(
  () => computeBrowserExtensionFingerprintSync(assets),
  debugName: 'browser-extension-fingerprint',
);

/// BUG-726：从已解压副本的 `fushi-defaults.js` 源码里解析 `build` 指纹。
/// 旧版副本（无 build 键）返回 null —— 与当前指纹必然不等，触发刷新，正是所求。
String? parseBrowserExtensionBuild(String defaultsJs) {
  final RegExpMatch? m = RegExp(
    'build:\\s*"([0-9a-f]+)"',
  ).firstMatch(defaultsJs);
  return m?.group(1);
}

// 解压目录名登记在 `AppStorageArea.browserExtension`：现名 `fushi-browser-extension`，
// 存量旧名 `hibiki-browser-extension`（Hibiki → Fushi 改名前的解压目录）。
//
// **不得删除对旧目录的维护**：浏览器的「加载已解压的扩展程序」按**绝对路径**记住扩展，
// 老用户的 Chrome/Edge 里那份仍指着旧目录。只改新名会让他们的扩展路径失效，且「目录
// 不存在就不刷新」的门会让旧副本永远停在改名当天的版本（BUG-726 的老病复发）。策略：
// 新安装只写新名，旧目录**存在才维护、绝不新建**，随用户自然淘汰。

/// 把随 app 打包的扩展文件解压到 `<appSupport>/fushi-browser-extension/`，返回该目录
/// 绝对路径（供用户在浏览器「加载已解压的扩展程序」时粘贴）。每次调用都更新到内置版本，保证与
/// app 内置版本一致（升级即刷新）。父目录见 [browserExtensionSupportRoot]。
///
/// 旧目录（[_legacyExtensionDestDir]）已存在时一并覆盖写入，保证老用户浏览器里那份
/// 跟着更新，不因改名停更。
///
/// 新目录旁边同时打一份 `.crx`（[browserExtensionCrxPath]，给只认 .crx 的手机浏览器）。
///
/// TODO-1087：传入 [serverConfig] 时，用其真值重写解压出的 `fushi-defaults.js`，
/// 于是扩展默认即连本机 app、无需用户手填 host/port/token。不传则保留打包内的占位默认。
Future<String> prepareBundledBrowserExtension({
  BrowserExtensionServerConfig? serverConfig,
}) async {
  final Map<String, Uint8List> assets = await _loadBundledExtensionAssets();
  final Directory dest = await _extensionDestDir();
  await _extractExtensionTo(dest, assets, serverConfig);
  await _writeCrx(dest);

  final Directory legacy = await _legacyExtensionDestDir();
  if (legacy.existsSync()) {
    await _extractExtensionTo(legacy, assets, serverConfig);
  }
  return dest.path;
}

/// 签名钥匙落 app 私有的平台 support 根：安卓的扩展目录在公共 Download，钥匙不能放那里。
Future<void> _writeCrx(Directory extensionDir) async {
  final Directory support = await AppPaths.platformSupportRootDirectory();
  await writeBrowserExtensionCrx(
    extensionDirectory: extensionDir,
    keyFile: File(
      AppStorageArea.browserExtensionCrxKey.pathUnder(support.path),
    ),
    mayCreateKey: !extensionSigningKeyPending,
  );
}

/// 目录内容刚变过：旁边有 `.crx` 就跟着重打，没有就不新建（用户没准备过新版扩展）。
/// 旧签名钥匙还没找回来时先不动它，下次启动由 [_crxIsStale] 认出来补打。
Future<void> _refreshCrxIfPresent(Directory extensionDir) async {
  if (!File(browserExtensionCrxPath(extensionDir.path)).existsSync()) return;
  try {
    await _writeCrx(extensionDir);
  } on BrowserExtensionSigningKeyPending catch (e) {
    debugPrint('$e');
  }
}

/// [dir] 旁边的 `.crx` 没跟上目录里的内容（上次没打成，或还只是占位）。目录最后落盘的是
/// `fushi-defaults.js`，`.crx` 总在它之后打，比它旧就是没跟上。
bool _crxIsStale(Directory dir) {
  final FileStat crx = FileStat.statSync(browserExtensionCrxPath(dir.path));
  if (crx.type == FileSystemEntityType.notFound) return false;
  return crx.size == 0 ||
      crx.modified.isBefore(
        FileStat.statSync(p.join(dir.path, _kDefaultsFileName)).modified,
      );
}

/// 把 [dest] 更新成内置扩展 [assets]，要么整份换新、要么保持旧副本不动
/// （[replaceBrowserExtensionCopy]）。
///
/// TODO-1087：给了 [serverConfig] 就用当前 server 真值生成 `fushi-defaults.js`。
/// BUG-726：其中带内容指纹 build；它最后落盘，磁盘上能读到新指纹 = 整份已就位。
Future<void> _extractExtensionTo(
  Directory dest,
  Map<String, Uint8List> assets,
  BrowserExtensionServerConfig? serverConfig,
) async => replaceBrowserExtensionCopy(dest, <String, List<int>>{
  ...assets,
  if (serverConfig != null)
    _kDefaultsFileName: utf8.encode(
      buildBrowserExtensionDefaultsJs(
        serverConfig,
        build: await computeBrowserExtensionFingerprint(assets),
      ),
    ),
}, commitFile: _kDefaultsFileName);

/// [dir] 这份副本**完整就位**的内容指纹。没有指纹（旧版副本）或上次更新没做完时为 null。
Future<String?> installedBrowserExtensionBuild(Directory dir) async {
  if (browserExtensionCopyInterrupted(dir)) return null;
  final String? source = await readAtomicallyWrittenTextFileIfExists(
    File(p.join(dir.path, _kDefaultsFileName)),
  );
  return source == null ? null : parseBrowserExtensionBuild(source);
}

/// 现在可以告诉扩展「磁盘上有这一版，去重载」的指纹（查词 / status 响应的
/// `extensionBuild`）。**只反映磁盘现状**：扩展收到不同的指纹就会从磁盘重载，报一个
/// 磁盘上还没有的版本会让它白白重载到旧文件（BUG-6330）。
///
/// - 有一份副本已是内置版本 → 内置指纹；
/// - 都不是（刷新失败）→ 磁盘上那份的真实指纹，读不出就 null（不下发）；
/// - 这台机器上没有副本 → 内置指纹：扩展若连得上来，加载的就不是 Fushi 维护的目录，
///   由扩展自己比对磁盘后提示用户。
Future<String?> publishableBrowserExtensionBuild() async {
  final String bundled = await bundledBrowserExtensionFingerprint();
  final List<String?> installed = <String?>[
    for (final Directory dir in <Directory>[
      await _extensionDestDir(),
      await _legacyExtensionDestDir(),
    ])
      if (dir.existsSync()) await installedBrowserExtensionBuild(dir),
  ];
  if (installed.isEmpty || installed.contains(bundled)) return bundled;
  return installed.nonNulls.firstOrNull;
}

/// 扩展解压的父目录：桌面是平台 app-support 根（**不跟数据根**——浏览器按绝对路径
/// 记住扩展，搬家会让已加载的扩展失效），但隔离测试根（`FUSHI_TEST_ROOT`）下落进
/// 测试根。曾经直接取平台目录：Mac 上 debug 包与用户正式版同 bundle id，集成测试
/// 一启动就把用户真实的扩展目录删掉重写，`fushi-defaults.js` 换成测试实例的 token。
///
/// 安卓是公共 `Download/Fushi/`：浏览器（Vivaldi）的「加载已解压的扩展程序」走系统
/// 文件夹选择器，只看得到共享存储，app 私有目录选不到（安装流程见
/// module_id.dart 的 `BrowserExtensionInstallFlow.android`）。写入前由安装助手确保全文件访问权限。
Future<Directory> browserExtensionSupportRoot({
  Map<String, String>? environment,
}) async {
  final Directory? testRoot = fushiTestDirectory(
    'app-support',
    environment: environment,
  );
  if (testRoot != null) return testRoot;
  if (Platform.isAndroid) {
    final String downloads =
        await ExternalPath.getExternalStoragePublicDirectory(
          ExternalPath.DIRECTORY_DOWNLOAD,
        );
    return Directory(p.join(downloads, 'Fushi'));
  }
  return AppPaths.platformSupportRootDirectory();
}

Future<Directory> _extensionDestDir() async {
  final Directory support = await browserExtensionSupportRoot();
  return Directory(AppStorageArea.browserExtension.pathUnder(support.path));
}

Future<Directory> _legacyExtensionDestDir() async {
  final Directory support = await browserExtensionSupportRoot();
  return Directory(
    AppStorageArea.browserExtension.legacyPathsUnder(support.path).single,
  );
}

/// 读出随 app 打包的全部扩展资产（相对路径 → 字节）。
Future<Map<String, Uint8List>> _loadBundledExtensionAssets() async {
  final AssetManifest manifest = await AssetManifest.loadFromAssetBundle(
    rootBundle,
  );
  final Iterable<String> keys = manifest.listAssets().where(
    (String k) => k.startsWith(_kBundlePrefix),
  );
  final Map<String, Uint8List> assets = <String, Uint8List>{};
  for (final String key in keys) {
    final String rel = key.substring(_kBundlePrefix.length);
    if (rel.isEmpty) continue;
    final ByteData data = await rootBundle.load(key);
    assets[rel] = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
  }
  return assets;
}

/// BUG-726：当前 app 内置扩展的内容指纹（进程内缓存；内置资产运行期不变）。
Future<String> bundledBrowserExtensionFingerprint() {
  final String? cached = _bundledFingerprintCache;
  if (cached != null) return Future<String>.value(cached);
  return _bundledFingerprintInFlight ??= _computeBundledFingerprint();
}

Future<String> _computeBundledFingerprint() async {
  try {
    final String build = await computeBrowserExtensionFingerprint(
      await _loadBundledExtensionAssets(),
    );
    _bundledFingerprintCache = build;
    return build;
  } finally {
    _bundledFingerprintInFlight = null;
  }
}

String? _bundledFingerprintCache;
Future<String>? _bundledFingerprintInFlight;

/// 改了 Fushi API 的密钥 / 端口后，把新真值写进本机已解压的扩展副本的
/// `fushi-defaults.js`（保留其 build 指纹，不重解压其它文件）。扩展在连接被拒（401 /
/// 连不上）时会重读该文件自愈；此前这里只在扩展**内容**变化时才重写，改密钥后
/// 扩展永远拿着旧 token，状态卡一直报「API 密钥不匹配」。
///
/// 两个副本目录都不存在（没装过扩展）时不落盘。返回是否真的改写了任一副本。
Future<bool> rewriteBrowserExtensionServerConfig(
  BrowserExtensionServerConfig serverConfig,
) async {
  bool changed = false;
  for (final Directory dir in <Directory>[
    await _extensionDestDir(),
    await _legacyExtensionDestDir(),
  ]) {
    if (!dir.existsSync()) continue;
    final File defaults = File(p.join(dir.path, _kDefaultsFileName));
    if (!defaults.existsSync()) continue;
    if (await rewriteBrowserExtensionDefaultsFile(defaults, serverConfig)) {
      await _refreshCrxIfPresent(dir);
      changed = true;
    }
  }
  return changed;
}

/// 按 [serverConfig] + 文件里原有的 build 重新生成 defaults；内容不同才写。
Future<bool> rewriteBrowserExtensionDefaultsFile(
  File defaults,
  BrowserExtensionServerConfig serverConfig,
) async {
  final String current = await readAtomicallyWrittenTextFile(defaults);
  final String next = buildBrowserExtensionDefaultsJs(
    serverConfig,
    build: parseBrowserExtensionBuild(current),
  );
  if (next == current) return false;
  // 扩展随时可能在读它，不能让它读到半截。
  await writeTextFileAtomically(defaults, next);
  return true;
}

/// BUG-726：app 启动时把 `<appSupport>/fushi-browser-extension/` 的已解压副本刷新到
/// 当前内置版本。此前该副本只在用户手动跑「安装扩展」助手时写入，app 升级从不刷新——
/// 用户浏览器里的扩展弹窗永远停在安装当天的旧版（BUG-621/688 修了也到不了浏览器）。
///
/// 改名后同时检查旧目录（[_legacyExtensionDestDir]）：老用户浏览器仍按绝对路径指着它，
/// 不一并刷新就等于对他们复发 BUG-726。两个目录各自独立判断陈旧、各自重解压。
///
/// - 两个副本目录都不存在（用户从没装过扩展）→ 不落盘、返回 false；
/// - 存在的副本 `fushi-defaults.js` 里的 build 指纹都与内置一致 → 已最新、返回 false；
/// - 否则把陈旧的那些整目录重解压（注入 [serverConfig] 真值 + 新指纹）→ 返回 true。
///
/// 一份失败不耽误另一份：都试过之后再抛出第一个错误，失败的那份保持旧内容。
Future<bool> refreshBundledBrowserExtensionIfStale({
  required BrowserExtensionServerConfig serverConfig,
}) async {
  final List<Directory> stale = <Directory>[];
  for (final Directory dir in <Directory>[
    await _extensionDestDir(),
    await _legacyExtensionDestDir(),
  ]) {
    if (!dir.existsSync()) continue;
    if (await installedBrowserExtensionBuild(dir) ==
        await bundledBrowserExtensionFingerprint()) {
      // 内容已是最新，但 server 真值（改过密钥 / 端口）可能已变：只重写 defaults。
      if (await rewriteBrowserExtensionDefaultsFile(
        File(p.join(dir.path, _kDefaultsFileName)),
        serverConfig,
      )) {
        await _refreshCrxIfPresent(dir);
      } else if (_crxIsStale(dir)) {
        await _refreshCrxIfPresent(dir);
      }
      continue;
    }
    stale.add(dir);
  }
  if (stale.isEmpty) return false;

  final Map<String, Uint8List> assets = await _loadBundledExtensionAssets();
  (Object, StackTrace)? failure;
  for (final Directory dir in stale) {
    try {
      await _extractExtensionTo(dir, assets, serverConfig);
      await _refreshCrxIfPresent(dir);
    } on Exception catch (error, stack) {
      failure ??= (error, stack);
    }
  }
  if (failure != null) Error.throwWithStackTrace(failure.$1, failure.$2);
  return true;
}
