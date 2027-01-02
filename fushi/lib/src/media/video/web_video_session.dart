// 网页站点视频的宿主会话（Windows WebView2）：两个宿主页共用的那一层。
//
// · 原生播放器页（VideoFushiPage 的网页档，用户看到的唯一网页视频播放器）：两档同一套播放器
//   外观与控件——「画质优先」是底层合成下的窗口宿主档（WebView2 子窗口垫在 Flutter 下面，硬件
//   PlayReady，Netflix 4K）；「制卡优先」是可捕获档（离屏纹理画在 Flutter 树里，软件 DRM ≤1080p，
//   帧可截）。本会话只负责环境、注入脚本、登录 cookie、JS 消息分派、页面命令与输入归属。
// · 内置网页播放器（WebVideoFushiPage）：只当制卡队列重放的后台宿主（可捕获档），不再给用户
//   当播放器打开；Flutter 叠层画在 WebView 上面，WebView 照常收输入。
//
// 两个宿主页用同一个 [WebVideoSession] + [WebVideoSurface]（gap-webvideo-11）：环境与登录
// cookie、注入脚本、WebView 设置（播放器必需项 + 浏览器广告拦截 / 网站设置权限 / 页内样式）、
// JS 调用包装（在途调用随表面死亡统一作废）、JS 消息分派、进程死亡后的重建都只在这里写一次，
// 宿主页之间的差别只是构造参数（[WebVideoSession.new]）和几个页面钩子
// （[WebVideoSession.onSurfaceCreated] / [WebVideoSession.onDocumentReady] /
// [WebVideoSession.onProcessGone]）。
//
// 本文件不碰播放状态：播放态由页面 glue 上报（[WebVideoSession.onState]），交给
// [WebVideoPlatformPlayer] 变成 media_kit 的 player.state。
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, listEquals, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/focus/webview_key_bridge.dart';
import 'package:fushi/src/media/manga/cookie/manga_web_view_environment.dart';
import 'package:fushi/src/media/video/web_video_bridge.dart';
import 'package:fushi/src/media/video/web_video_browser_settings.dart';
import 'package:fushi/src/media/video/web_video_hosting.dart';
import 'package:fushi/src/media/video/web_video_login_migration.dart';
import 'package:fushi/src/media/video/underlay_composition.dart'
    show UnderlayInputExclusion, underlayInputExclusions;
import 'package:fushi/src/media/video/web_video_shaders.dart';
import 'package:fushi/src/media/video/web_video_subtitle_media.dart'
    show webVideoCookieHeader;
import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show youtubeVideoIdOrNull;
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart'
    show RemoteMineResult;
import 'package:fushi_engine/sync/immersion_mine_payload.dart'
    show PageMediaClip;
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/webview/webview_death_guard.dart';
import 'package:fushi/src/lookup/hover_lookup_modifier.dart';
import 'package:fushi/src/webview/web_payload_limits.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/web_adblock/web_adblock_wiring.dart';
import 'package:fushi/src/web_browser/data/web_browser_site_settings.dart';
import 'package:fushi/src/web_browser/tab_view/web_browser_page_settings.dart';
import 'package:fushi/src/web_browser/tab_view/web_browser_new_window_policy.dart';
import 'package:fushi/src/web_browser/tab_view/web_browser_permissions.dart';
import 'package:fushi/src/web_browser/tab_view/web_browser_popup_notice.dart';
import 'package:fushi/src/webview/webview_new_window.dart';

/// JS→Dart 单一 handler 名（glue 的 `HANDLER`），载荷按 `type` 分派。
const String kWebVideoJsHandler = 'fushiWebVideo';

/// WebView2 持焦时截获视频快捷键交回 Dart 的桥 handler 名。
const String kWebVideoKeyBridgeHandler = 'fushiWebVideoKeys';

// ── WebView2 环境 ─────────────────────────────────────────────────────────────

/// 可捕获 WebView2 环境单例（参数见 [kWebVideoCapturableBrowserArguments]）。environment 级参数
/// 不能运行期切换，且同 user data folder 的多个 env 参数必须逐字一致，故用独立目录（独立 cookie
/// 罐）：登录态开页时从共享罐按需抄（[copyWebVideoLoginCookies]），页面关掉时抄回
/// （[syncWebVideoLoginToBrowser]）。
Future<WebViewEnvironment>? _capturableEnv;

/// 目录：测试 runner 给了 `FUSHI_WEBVIEW2_USER_DATA_FOLDER` 就放它旁边（隔离），否则
/// `%LOCALAPPDATA%\Fushi\WebVideoWebView2`（与 runner 的 OverlayUserDataFolder 命名法一致）。
String webVideoCapturableUserDataFolder() {
  final String? testFolder =
      Platform.environment['FUSHI_WEBVIEW2_USER_DATA_FOLDER'];
  if (testFolder != null && testFolder.isNotEmpty) {
    return '$testFolder-webvideo';
  }
  final String base = Platform.environment['LOCALAPPDATA'] ?? '.';
  return '$base\\Fushi\\WebVideoWebView2';
}

/// 可捕获档（「制卡优先」）环境的浏览器参数。
///
/// fork 的显示链路是 composition 宿主：WebView2 把画面交进 fork 自建的 visual，再由 WGC 从这个
/// visual 截进 Flutter 纹理。**不能带 `--disable-direct-composition`**（BUG-5893）：在 WebView2
/// 158 运行时上（2026-11 实测），关掉 DirectComposition 后浏览器进程不再往宿主 visual 里出画面，
/// WGC 截不到任何帧，播放页只剩纹理下面的底色（整片白），网页里的视频照常在播、字幕照常出。
/// 2026-08 在旧运行时上实测时它还能出画面（当时用来让 Widevine 软件解密的视频不进 DComp
/// overlay、可被截取，见 `docs/plans/2026-08-29-web-video-player-anime4k.md` §5）。
///
/// 加密视频要另关「视频 overlay」：Chromium 把受保护视频（含 Widevine 软件解密）一律放进
/// DirectComposition overlay（`components/viz/service/display/dc_layer_overlay.cc`
/// `IsOverlayRequiredForQuad`），这类 overlay 的交换链带 `DXGI_SWAP_CHAIN_FLAG_DISPLAY_ONLY`
/// （`ui/gl/swap_chain_presenter.cc`），WGC 只截到黑。`--disable_direct_composition_video_overlays`
/// 是 GPU 驱动 workaround 的命令行开关（`gpu/config/gpu_driver_bug_list.cc`
/// `AppendWorkaroundsFromCommandLine`，**下划线**写法；连字符的 `disable-direct-composition-video-overlays`
/// 在 Chromium 里不存在、是空操作），置位后 `DirectCompositionOverlaysSupported()` 为 false，
/// 视频（含加密视频）照常合成进主画面再交给宿主 visual。WebView2 158 实测（BUG-5893，
/// `integration_test/web_video_builtin_capture_itest.dart`）：开关传到 GPU 进程，
/// dash.js Widevine 样例截到真画面、YouTube 不受影响；不带它时加密样例整片黑。
const String kWebVideoCapturableBrowserArguments =
    '--autoplay-policy=no-user-gesture-required '
    '--disable_direct_composition_video_overlays';

/// 集成测试换参数用（BUG-5893 回归：换回旧参数时截取体检应当失败）。只在本进程第一次建
/// 可捕获环境之前设置才生效（环境是进程级单例，参数不能运行期切换）。
@visibleForTesting
String? debugWebVideoCapturableBrowserArgumentsOverride;

Future<WebViewEnvironment> webVideoCapturableEnvironment() {
  return _capturableEnv ??= WebViewEnvironment.create(
    settings: WebViewEnvironmentSettings(
      userDataFolder: webVideoCapturableUserDataFolder(),
      additionalBrowserArguments:
          debugWebVideoCapturableBrowserArgumentsOverride ??
          kWebVideoCapturableBrowserArguments,
    ),
  );
}

/// 可捕获档的环境重建入口：内置网页播放器页的 WebView 进程死了（WebView2 ProcessFailed，fork
/// 转成 onRenderProcessGone；Dart 侧分不出死的是渲染进程还是整个浏览器进程）就丢掉缓存的单例，
/// 下次 [webVideoCapturableEnvironment] 在同一目录 / 同一参数上重建。浏览器进程没了旧环境就是
/// 废的，新 WebView 建在它上面只会再死一次；只是渲染进程没了时，同目录同参数的新环境会直接
/// 接回还活着的浏览器进程（WebView2 的环境共享规则），照样可用。
///
/// 旧环境**不释放**：它是进程级单例，登录回抄（[syncWebVideoLoginToBrowser]）或另一页可能还
/// 拿着同一个引用；浏览器进程还活着时释放会把别人用着的环境拆掉。独立 cookie 罐在磁盘上，
/// 浏览器进程重启不丢登录态，重建后不用再抄。
void discardWebVideoCapturableEnvironment() {
  _capturableEnv = null;
}

/// 网页视频一句制卡走哪条路（唯一判据，gap-webvideo-4）：YouTube 能按视频 id + 字幕时间窗从真实
/// 视频流直接裁音频与画面（与浏览器扩展、手机遥控同一条 `FushiRemoteMiningService.mineImmersion`
/// 的 YouTube 分支），返回视频 id；其它站点返回 null，只能进制卡队列等可捕获档逐句重放。
String? webVideoDirectMineVideoId(String href) => youtubeVideoIdOrNull(href);

/// 直裁一句，裁不出来就退回制卡队列。内置网页播放器页（本页制卡 / 顶层查词窗口制卡 / 手机遥控
/// 制卡）与原生播放器页网页档的制卡共用，分流规则只在这里写一次。
///
/// 只有「这条路拿不到媒体」才退回队列：结局标了 [RemoteMineResult.mediaUnavailable]（流解析
/// 失败、裁剪缺音频中止）或 [mineDirect] 抛出——重放录的是播放出来的画面与声音，不依赖流解析。
/// 原因交给 [onFallback]，调 [enqueue] 入队后返回 null。[enqueue] 抛出照常向外抛（入队也失败
/// 了，调用方要报错）。
///
/// 其余结局原样返回，由调用方当场报：`success` / `duplicate`（重复卡不入队：重放出来还是同一张
/// 重复卡），以及与取媒体无关的失败——`notConfigured`、落卡阶段的 Anki 错误、无效时间窗。这些
/// 排进队列重放也会在同一处再失败，还要先白跑一整趟重放，用户当下却只看到「已加入制卡队列」。
Future<RemoteMineResult?> mineWebVideoCueDirectOrQueue({
  required Future<RemoteMineResult> Function() mineDirect,
  required Future<void> Function() enqueue,
  void Function(String reason)? onFallback,
}) async {
  String reason;
  try {
    final RemoteMineResult res = await mineDirect();
    if (!res.mediaUnavailable) return res;
    reason = res.message ?? res.detail ?? res.result;
  } catch (e) {
    reason = '$e';
  }
  onFallback?.call(reason);
  await enqueue();
  return null;
}

/// 站点投来一条轨（[updatedKey]）之后，要不要把当前轨整份重灌进字幕 controller（内置网页播放器
/// 页与原生播放器页的网页档共用这条判据）。
///
/// live 轨边看边长，每采到一句 bridge 就把整条轨同 key 重投一次；当前显示的若是另一条整轨
/// （整轨优先于 live 轨），那些重投只该进轨集，不该把当前那条几百上千句的整轨重灌一遍（每次
/// `setCues` 都重建索引并通知字幕列表等监听者）。只有两种情况要灌：选轨结果变了，或更新的
/// 正是当前轨。
bool webVideoTrackUpdateNeedsReload({
  required String updatedKey,
  required String? previousActiveKey,
  required String? nextActiveKey,
}) => nextActiveKey != previousActiveKey || updatedKey == nextActiveKey;

/// 窗口宿主档（4K）环境：不关 DirectComposition（硬件 PlayReady 的受保护输出要走 DComp
/// overlay），带 fork 的窗口宿主哨兵。与 app 内浏览器**同一 user data folder、同一
/// 套 Chromium 参数**（fork 把哨兵剥掉再交给 WebView2），所以是同一个 cookie 罐：浏览器里登录
/// 的站点播放页直接是登录态，反之亦然。环境由 [MangaWebViewEnvironment.obtainWindowedHosting]
/// 统一提供（代理设置变化时随浏览器环境一起换）。
///
/// 首次调用时把旧版独立 4K profile 里的登录迁进共享罐（[migrateWebVideoLegacyLogin]，一次性，
/// 只补缺）。
Future<WebViewEnvironment> webVideoWindowedEnvironment() async {
  final WebViewEnvironment env =
      await MangaWebViewEnvironment.obtainWindowedHosting();
  final String? sharedFolder = MangaWebViewEnvironment.currentUserDataFolder;
  if (sharedFolder != null) {
    await migrateWebVideoLegacyLogin(
      shared: env,
      sharedFolder: sharedFolder,
      capturableFolder: webVideoCapturableUserDataFolder(),
    );
  }
  return env;
}

/// 窗口宿主档环境的浏览器进程没了（WebView2 ProcessFailed，fork 转成 onRenderProcessGone）：
/// 丢掉缓存，下次 [webVideoWindowedEnvironment] 在同一目录 / 同一参数上重建。同目录同参数的新
/// 环境在旧浏览器进程还活着时会直接接到它上面（WebView2 的环境共享规则），所以只是渲染进程死了
/// 也照样可用。返回被换下的旧环境：播放器页**不**释放它（进程级缓存，别的页面可能还拿着同一个
/// 对象，见 [WebVideoSession.recoverFromProcessGone]）。
Future<WebViewEnvironment>? discardWebVideoWindowedEnvironment() =>
    MangaWebViewEnvironment.discardWindowedHosting();

// ── 浏览器广告拦截 ─────────────────────────────────────────────────────────

/// 建网页播放器 WebView 前把浏览器的广告拦截引擎暖进内存（两个宿主页同一段）：与浏览器标签页
/// 同法，先等缓存引擎进内存（本地反序列化，不等网络），否则首页子资源请求与 documentStart 取的
/// cosmetic 都落在空引擎上；联网刷新过期列表留在后台。失败只记日志（最坏是本页不拦广告）。
Future<void> warmWebVideoAdblock(
  WebAdblockWarmup adblock, {
  required String logTag,
}) async {
  void logError(Object e, StackTrace s) =>
      ErrorLogService.instance.log(logTag, e, s);
  unawaited(adblock.ensureLoaded().catchError(logError));
  await adblock.ensureEngineWarm().catchError(logError);
}

// ── 注入脚本 / cookie ───────────────────────────────────────────────────────

/// WebView2 持焦期间截获视频页键盘解析认领的全部绑定（token 直接取注册表序列化形式，
/// 用户改绑后重开页面即生效），交回 Dart 按同一张分派计划（[ShortcutSurface.video]）解析。
/// 输入框里打字照常放行（登录页要能输密码，见 [webViewKeyBridgeScript]）。
///
/// 键表由 [ShortcutSurface.video] 的自解析层在键盘通道上的动作**派生**，不手列：回传端
/// （`_onWebKeyToken` → `resolveDictionaryPopupInputToken(surface: video)`）按同一份层表
/// 解析，两端天然同范围。BUG-5895：旧版手列「video 全部 + 返回」，漏了视频页从 global
/// 认领的全屏键（F11，BUG-2462）——网页一拿 OS 键盘焦点，F11 就只进 DOM、Flutter 收不到。
String webVideoKeyBridgeScript(FushiShortcutRegistry registry) {
  final ({List<String> keys, List<String> popupKeys}) tokens =
      webVideoKeyBridgeTokens(registry);
  return webViewKeyBridgeScript(
    handlerName: kWebVideoKeyBridgeHandler,
    keys: tokens.keys,
    popupKeys: tokens.popupKeys,
    forwardRepeats: false,
    stopPropagation: true,
  );
}

/// [webVideoKeyBridgeScript] 的两张键表。[keys] 恒截获：[ShortcutSurface.video] 自解析层
/// （[ShortcutSurface.resolvedLayers]，不含条件覆盖层）在键盘通道上的动作（BUG-5895，派生
/// 不手列）。[popupKeys] 是查词弹窗自己四个动作（[ShortcutScope.dictionaryPopup] 的覆盖层）
/// 的键（BUG-5968：页面 WebView 持焦时弹窗的键也要回到 Dart，由页面的 token 落地点按视频
/// 计划解析），**只在有可见弹窗时**截获——网站是第三方内容，弹窗没开时它照常收到这些
/// 组合键（默认 Ctrl+Enter）。会话用 [DictionaryPopupKeyBridgeSync] 推开关。已在 [keys]
/// 里的 token 不重复进 [popupKeys]。
({List<String> keys, List<String> popupKeys}) webVideoKeyBridgeTokens(
  FushiShortcutRegistry registry,
) {
  List<String> tokensOf(Iterable<ShortcutAction> actions) => <String>{
    for (final ShortcutAction action in actions)
      for (final InputBinding b
          in registry.bindingsFor(action).keyboardBindings)
        b.bridgeToken,
  }.toList(growable: false);
  final List<String> keys = tokensOf(<ShortcutAction>[
    for (final ScopeLayer layer in ShortcutSurface.video.resolvedLayers)
      ...layer.actionsOn(ShortcutChannel.keyboard),
  ]);
  return (
    keys: keys,
    popupKeys: tokensOf(
      ShortcutAction.actionsForScope(ShortcutScope.dictionaryPopup),
    ).where((String t) => !keys.contains(t)).toList(growable: false),
  );
}

/// document-start 注入脚本：垫片（可选）→ 全部站点 bridge（各自按当前文档 host 自判，见
/// [webVideoHostGuardedBridgeSource]：document-start 脚本建 WebView 时就定死，按起始页选 bridge
/// 的话换站后就没有 bridge）→ adapters → providers →（可选）原生字幕开关 → glue →（可选）悬停
/// 查词 → 键盘桥。资产读取失败直接抛（调用方落失败态）。
Future<UnmodifiableListView<UserScript>> loadWebVideoUserScripts({
  required bool softwareDrm,
  required String keyBridgeScript,
  bool pageLookup = false,
  bool hideNativeSubtitles = false,
}) async {
  final List<String> sources = <String>[
    // 垫片必须排第一：站点脚本一跑就会抓走原始 EME 函数引用。
    if (softwareDrm) await rootBundle.loadString(kWebVideoEmeShimAsset),
    for (final (String asset, List<String> hosts) in kWebVideoSiteBridges)
      webVideoHostGuardedBridgeSource(
        await rootBundle.loadString(asset),
        hosts,
      ),
    await rootBundle.loadString(kWebVideoAdaptersAsset),
    await rootBundle.loadString(kWebVideoProvidersAsset),
    // 站点字幕在页面第一帧之前就藏（glue 装载即读这个开关），不等 onLoadStop。
    if (hideNativeSubtitles) kWebVideoHideNativeSubtitlesPrelude,
    await rootBundle.loadString(kWebVideoGlueAsset),
    if (pageLookup) await rootBundle.loadString(kWebVideoPageLookupAsset),
    keyBridgeScript,
  ];
  return UnmodifiableListView<UserScript>(<UserScript>[
    for (final String src in sources)
      UserScript(
        source: src,
        injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
      ),
  ]);
}

/// 登录 cookie 的来源：共享 cookie 罐（app 内浏览器 = 原生播放器页网页档，见
/// [MangaWebViewEnvironment]）。只有可捕获档（内置档）还是独立罐，开页时从这里按需抄一份；
/// 制卡队列在内置档里重放，用户在浏览器 / 播放页里登录的都在共享罐里。
const List<Future<WebViewEnvironment?> Function()> kWebVideoLoginCookieSources =
    <Future<WebViewEnvironment?> Function()>[MangaWebViewEnvironment.obtain];

/// 可捕获档是独立 cookie 罐（[kWebVideoCapturableBrowserArguments] 与共享罐参数不同 → 独立 user
/// data folder）：把 [sources]（默认 [kWebVideoLoginCookieSources]）里已登录的站点 cookie 复制到
/// [to]，用户不用登录两次。目标是共享罐（浏览器 / 窗口宿主档）时不要调——同一个罐。
/// 尽力而为：单个来源失败只记日志、不挡其它来源（最坏是站点要求登录）。不回报「新加了几条」：
/// 没有调用方用得上（浏览器侧自己比 cookie 名集合，见 [webBrowserSiteCookieNames]），为它预读
/// 一遍目标罐只是白走一次平台通道。
Future<void> copyWebVideoLoginCookies({
  required Uri uri,
  required WebViewEnvironment to,
  List<Future<WebViewEnvironment?> Function()> sources =
      kWebVideoLoginCookieSources,
}) async {
  final WebUri url = WebUri('${uri.scheme}://${uri.host}/');
  final CookieManager dst = CookieManager.instance(webViewEnvironment: to);
  for (final Future<WebViewEnvironment?> Function() source in sources) {
    try {
      final WebViewEnvironment? from = await source();
      // 没有显式环境（非 Windows / 建不出来）或就是目标自己：没东西可抄。
      if (from == null || identical(from, to)) continue;
      final List<Cookie> cookies = await CookieManager.instance(
        webViewEnvironment: from,
      ).getCookies(url: url);
      for (final Cookie c in cookies) {
        await dst.setCookie(
          url: url,
          name: c.name,
          value: c.value.toString(),
          domain: c.domain,
          path: c.path ?? '/',
          // 会话 cookie 不带 expires（fork 已把 CDP 的秒转成毫秒、会话回 null）。
          expiresDate: c.isSessionOnly == true ? null : c.expiresDate,
          isSecure: c.isSecure,
          isHttpOnly: c.isHttpOnly,
        );
      }
    } catch (e) {
      ErrorLogService.instance.log('web_video', 'cookie copy: $e');
    }
  }
}

/// 反方向：可捕获档（内置档）页里的站点登录态抄回共享 cookie 罐（[MangaWebViewEnvironment]）。
/// 用户也会在内置档页里登录；不抄回去的话浏览器与原生播放器页看同一个站点还是未登录
/// （BUG-3801）。**只在内置档页关掉时调**：窗口宿主档就住在共享罐里，没东西可抄，抄可捕获档
/// 反而会拿它开页时的旧值盖掉共享罐里的新值（BUG-4818：[WebVideoSession.dispose] 曾经也调）。
/// 非 Windows / 共享环境建不出来时什么都不做。
Future<void> syncWebVideoLoginToBrowser(Uri uri) {
  final String host = uri.host.toLowerCase();
  if (host.isEmpty) return Future<void>.value();
  final Future<void> started = _syncWebVideoLoginToBrowser(uri);
  final Future<void> settled = started.then<void>((_) {}, onError: (_) {});
  _browserLoginSyncs[host] = settled;
  unawaited(
    settled.whenComplete(() {
      if (identical(_browserLoginSyncs[host], settled)) {
        _browserLoginSyncs.remove(host);
      }
    }),
  );
  return started;
}

/// 每个 host 正在进行的 [syncWebVideoLoginToBrowser]（内置档页 dispose 发起的那次）。
final Map<String, Future<void>> _browserLoginSyncs = <String, Future<void>>{};

/// 等 [uri] 这个站点正在进行的回抄完成（没有就立刻完成）：浏览器标签页回到前台时先等它，
/// 再看自己的 cookie 有没有变。
Future<void> webVideoBrowserLoginSyncSettled(Uri uri) =>
    _browserLoginSyncs[uri.host.toLowerCase()] ?? Future<void>.value();

/// app 内浏览器里 [uri] 站点当前的 cookie 名（非 Windows / 读不到时为空集）。
Future<Set<String>> webBrowserSiteCookieNames(Uri uri) async {
  if (uri.host.isEmpty) return <String>{};
  try {
    final WebViewEnvironment? browser = await MangaWebViewEnvironment.obtain();
    if (browser == null) return <String>{};
    final List<Cookie> cookies = await CookieManager.instance(
      webViewEnvironment: browser,
    ).getCookies(url: WebUri('${uri.scheme}://${uri.host}/'));
    return <String>{for (final Cookie c in cookies) c.name};
  } catch (e) {
    ErrorLogService.instance.log('web_video', 'browser cookie names: $e');
    return <String>{};
  }
}

Future<void> _syncWebVideoLoginToBrowser(Uri uri) async {
  final WebViewEnvironment? browser;
  try {
    browser = await MangaWebViewEnvironment.obtain();
  } catch (e) {
    ErrorLogService.instance.log('web_video', 'browser env: $e');
    return;
  }
  if (browser == null) return;
  await copyWebVideoLoginCookies(
    uri: uri,
    to: browser,
    sources: const <Future<WebViewEnvironment?> Function()>[
      webVideoCapturableEnvironment,
    ],
  );
}

bool _webVideoHostOn(String host, String domain) {
  final String h = host.toLowerCase();
  return h == domain || h.endsWith('.$domain');
}

bool _webVideoIsNetflixHost(String host) =>
    kWebVideoNetflixHosts.any((String d) => _webVideoHostOn(host, d));

bool _webVideoIsYoutubeHost(String host) =>
    _webVideoHostOn(host, 'youtube.com') || _webVideoHostOn(host, 'youtu.be');

/// 站点有没有可靠的「观看页」地址形状（**唯一真相源**）：Netflix 与 YouTube 能从地址分出
/// 「正在看某一集」与浏览 / 选集页（[webVideoIsWatchPage]）；其它站点分不出，任何一页都可能
/// 是观看页。由它驱动：观看页自动交给播放器层（`webBrowserShouldHandOffWatchPage`）、站点格
/// 的「用 Fushi 播放」开关提供哪一种（`webBrowserSitePlayerModeOf`）。
bool webVideoSiteHasWatchShape(String host) =>
    _webVideoIsNetflixHost(host) || _webVideoIsYoutubeHost(host);

/// 站点的观看页是否**必须**交给播放器层、不看用户标记：Netflix——浏览器标签页的画面是捕获
/// 合成的，DRM 视频捕获是纯黑；只有播放器层的窗口宿主档有硬件 PlayReady。
bool webVideoSiteForcesPlayer(String host) => _webVideoIsNetflixHost(host);

/// 页面地址是不是「正在看某一集」的播放页（自动进播放器档的判据）：Netflix 的
/// `/watch/<id>`、YouTube 的 `/watch` `/shorts` `/live` `/embed` 与 youtu.be 短链。浏览 /
/// 详情页上的预告片、悬停预览也是 `<video>`，但不算——那里用户是在选集。没有观看页形状的
/// 站点（[webVideoSiteHasWatchShape] 为 false）有视频就算（与改动前一致）。
bool webVideoIsWatchPage(String href) {
  final Uri? uri = Uri.tryParse(href);
  if (uri == null) return false;
  final String host = uri.host;
  final String path = uri.path;
  if (_webVideoIsNetflixHost(host)) return path.startsWith('/watch/');
  if (_webVideoHostOn(host, 'youtu.be')) return path.length > 1;
  if (_webVideoHostOn(host, 'youtube.com')) {
    return path == '/watch' ||
        path.startsWith('/shorts/') ||
        path.startsWith('/live/') ||
        path.startsWith('/embed/');
  }
  return true;
}

// ── 会话 ───────────────────────────────────────────────────────────────────

/// 一本网页站流媒体书的宿主会话：原生播放器页的「画质优先」（窗口宿主档 + 底层合成）/
/// 「制卡优先」（可捕获档离屏纹理），以及制卡重放宿主（内置网页播放器页，可捕获档）。
///
/// 生命周期：页面 [prepare] 成功后把 [WebVideoSurface] 挂进视频区最底层（同一棵子树、
/// 稳定 key，加载 / 就绪切换不重建），页面 dispose 时 [dispose]。WebView 自身随 widget 销毁。
class WebVideoSession {
  WebVideoSession({
    required this.bookUid,
    required this.pageUrl,
    this.hosting = WebVideoHosting.windowed,
    this.softwareDrm = false,
    this.underlay = true,
    this.pageLookup = true,
    this.hideNativeSubtitles = true,
    this.onTrack,
    this.onState,
    this.onKeyToken,
    this.onPageLookup,
    this.hoverLookupModifier,
    this.onSeekDone,
    this.onTrackFailed,
    this.onCommandFailed,
    this.onNetflixMetadata,
    this.adblock,
    this.browserPrefs,
    this.onSurfaceCreated,
    this.onDocumentReady,
    this.onProcessGone,
  });

  /// 宿主档：[WebVideoHosting.windowed] = 窗口宿主档环境（与 app 内浏览器同一个 cookie 罐，
  /// 硬件 DRM）；[WebVideoHosting.builtin] = 可捕获档环境（独立罐，开页时从共享罐抄登录态）。
  final WebVideoHosting hosting;

  /// 软件 DRM 垫片 + 去掉 Edg/ 的 UA（只在可捕获的内置档有意义，见 [kWebVideoChromeUserAgent]）。
  final bool softwareDrm;

  /// 底层合成宿主（原生播放器页的「画质优先」档）：WebView2 子窗口垫在 Flutter 下面，输入归属 /
  /// 挖洞 / 被盖住时停收输入都由本会话下发（[syncInput] / [setCovered] /
  /// [setInputExclusions]），网页深色只在网页档生效。离屏纹理宿主（原生播放器页的「制卡优先」档、
  /// 内置网页播放器）为 false：WebView 是 Flutter 树里的纹理，输入由宿主页的命中测试管，不套
  /// 网页深色。
  final bool underlay;

  /// 网页档里按住修饰键悬停查站点任意文字（[kWebVideoPageLookupAsset]）。
  final bool pageLookup;

  /// 站点自己的字幕从第一帧起就藏（字幕归 Fushi 叠层）；运行中改用 [setNativeSubtitlesHidden]。
  final bool hideNativeSubtitles;

  /// 新建（含进程死亡后重建）的 WebView 控制器就绪、本会话的接线做完之后（宿主页挂超分、
  /// 静音预起之类绑在这个 WebView 上的东西）。
  void Function(InAppWebViewController controller)? onSurfaceCreated;

  /// 每个文档加载完、本会话自己的重挂（悬停查词键、整轨重投、页面模式）做完之后：宿主页把属于
  /// 当前文档、整页导航会丢的页面状态（DOM 字幕层样式、chrome 隐藏……）重挂一遍。
  void Function()? onDocumentReady;

  /// 进程死亡、本会话已作废死表面（在途 JS 调用以 null 结束、控制器置空、[surfaceGeneration]
  /// 前进）之后、换环境之前：宿主页作废自己绑在死表面上的状态。抛出由 death guard 记录，
  /// 重建照样进行。
  Future<void> Function()? onProcessGone;

  /// 浏览器的广告拦截服务（与 app 内浏览器标签页同一个，[webVideoSurfaceWiring]）；null = 不接
  /// （测试宿主）。
  final WebAdblockPolicy? adblock;

  /// 浏览器的偏好 / 网站设置所在的偏好库（网页深色、按站点权限，见
  /// `web_video_browser_settings.dart`）；null = 不接（测试宿主）。改了浏览器设置，已打开的本页
  /// 当场跟上（[_onBrowserPrefsChanged]）。
  final PreferencesRepository? browserPrefs;

  /// seek 回执（[WebVideoPlatformPlayer.applySeekDone]）。
  void Function(WebVideoSeekDone done)? onSeekDone;

  /// 站点整轨抓取失败（store key）。
  void Function(String key)? onTrackFailed;

  /// 页面命令异步失败（目前只有 play 被自动播放策略拒绝）。
  void Function(String command, String error)? onCommandFailed;

  /// Netflix metadata 接口回执：成功时 [text] 是原文，失败时为 null、[error] 是原因。
  void Function(String movieId, String? text, String error)? onNetflixMetadata;

  /// 书架流媒体书 uid（写进每条 cue 的 bookKey）；站内换集落成新书时由页面改写。
  String bookUid;

  /// 起始页（书的 `videoPath`）。
  final String pageUrl;

  /// 站点字幕轨（整轨；live 轨边看边长，同 key 重复投递）。
  void Function(WebVideoTrack track)? onTrack;

  /// 页面播放态快照（glue 每 250 ms 轮询、变化才投）。
  void Function(WebVideoPlaybackState state)? onState;

  /// WebView2 持焦时截获的快捷键 token（[InputBinding.serialize] 形式）。
  void Function(String token)? onKeyToken;

  /// 网页档 Shift 悬停在站点文字上（[kWebVideoPageLookupAsset]）。
  void Function(WebVideoLookupRequest request)? onPageLookup;

  /// 悬停查词按住的键（每次页面加载读一次，设置改了下一页即生效）；null = Shift。
  final HoverLookupModifier Function()? hoverLookupModifier;

  WebViewEnvironment? _environment;
  UnmodifiableListView<UserScript>? _userScripts;

  /// 浏览器广告拦截接线（[prepare] 里建；渲染进程死后重建 WebView 沿用同一份）。
  WebAdblockWiring? _adblock;

  /// 最近一次下发给页面的网页深色状态；null = 新建的 WebView 还没同步过。
  bool? _appliedPageDark;
  InAppWebViewController? _web;
  Object? _viewId;
  bool _disposed = false;

  /// 键桥里弹窗动作的键只在有可见查词弹窗时截获：开关跟随登记处推进当前文档
  /// （[webVideoKeyBridgeTokens]）。WebView 重建（进程死亡）后 [evaluateRaw] 自动作用在
  /// 新表面上；每个文档就绪时补推一次（[_onLoadStop]）。
  late final DictionaryPopupKeyBridgeSync _popupKeySync =
      DictionaryPopupKeyBridgeSync(evaluate: evaluateRaw);

  /// 在途的 [evaluate] 调用，每次调用一个、结束即移出。死进程上的 `evaluateJavascript` 可能永不
  /// 返回：表面死亡时 [recoverFromProcessGone] 把还在飞的全部以 null 结束，在途调用随表面一起
  /// 作废，不把等它的人（制卡重放循环、遥控命令）挂死。不在一个长寿 future 上为每次调用挂监听
  /// ——表面不死时那些监听连同调用结果会一直被引用，长时间看片只增不减。
  final Set<Completer<Object?>> _inflight = <Completer<Object?>>{};

  /// 表面的「代」：每次进程死亡 +1（[recoverFromProcessGone]）。等页面的人（制卡重放循环）开跑
  /// 时记下，之后据此判断录到的东西是不是同一个表面上的。
  int get surfaceGeneration => _surfaceGeneration;
  int _surfaceGeneration = 0;

  /// 当前 WebView 控制器；还没建 / 进程死后到重建前为 null。截图、超分这类直接作用在 WebView
  /// 上的操作用它；页面命令一律走 [evaluate]。
  InAppWebViewController? get controller => _web;

  /// 当前 WebView 的平台视图 id（fork 的平台通道 / 超分按它寻址）；没有表面时为 null。
  Object? get platformViewId => _viewId;

  /// 最近一次上报的播放态（制卡入队要 href / videoKey）。
  WebVideoPlaybackState? get lastState => _lastState;
  WebVideoPlaybackState? _lastState;

  /// 当前是不是播放器档（页面只留画面、输入归 Flutter）；否则是网页档（整页可点）。
  bool get playerMode => _playerMode;
  bool _playerMode = false;

  /// 主框架当前地址（空 = 还没导航）。播放器层只当播放器：唯一的消费者是「离开观看页就回
  /// 浏览器」（`web_source.part.dart` `_onWebNav`），以及进程重建要回到的地址。
  final ValueNotifier<String> mainFrameUrl = ValueNotifier<String>('');

  /// WebView2 子窗口当前是否收输入；null = 新建的 WebView 还没同步过。
  bool? _inputEnabled;

  /// 本页被别的路由（对话框 / 菜单 / 底部面板 / 新页）盖住：那些都画在网页上面，网页
  /// 不能再收输入，否则点不到（[setCovered]）。
  bool _covered = false;

  /// 子窗口上挖掉的输入区（相对 WebView 左上角的逻辑 px，见 [setInputExclusions]）。
  List<UnderlayInputExclusion> _exclusions = const <UnderlayInputExclusion>[];

  /// 已下发给新建 WebView 的挖洞表；null = 还没同步过。
  List<UnderlayInputExclusion>? _sentExclusions;

  bool get isReady => _environment != null && _userScripts != null;

  /// WebView（重）建时打开的地址：首建是起始页；进程死后重建回到死前所在的页面
  /// （[recoverFromProcessGone]），不把用户甩回起始页。
  String get surfaceUrl => _surfaceUrl ?? pageUrl;
  String? _surfaceUrl;

  /// 渲染 / 浏览器进程死后、表面重建前（[WebViewDeathGuard] 的 flushBeforeRebuild）：换一个新的
  /// 窗口宿主档环境（浏览器进程没了旧环境就是废的；只是渲染进程没了新环境会接回同一个浏览器
  /// 进程），并记下重建后要回到的地址。登录态在共享罐里，不用抄。失败抛出由 death guard 记录——重建
  /// 照样进行，最坏是新 WebView 在旧环境里建不出来，与修复前一样停在死页面。
  ///
  /// 旧环境**不释放**：窗口宿主档环境是进程级缓存（[MangaWebViewEnvironment.obtainWindowedHosting]），
  /// 别的原生播放器页、窗口档的网页播放器页（`WebVideoFushiPage._recoverFromProcessGone` 同一
  /// 判断）拿的是同一个对象；只是渲染进程死了时浏览器进程还活着，这边释放会把别人正用着的环境
  /// 拆掉。代理变更重建共享环境时由 `MangaWebViewEnvironment._create` 统一释放。
  Future<void> recoverFromProcessGone() async {
    if (_disposed) return;
    _surfaceGeneration += 1;
    _abandonInflight();
    final String current = mainFrameUrl.value;
    final String lastHref = _lastState?.href ?? '';
    if (current.isNotEmpty) {
      _surfaceUrl = current;
    } else if (lastHref.isNotEmpty) {
      _surfaceUrl = lastHref;
    }
    _web = null;
    _viewId = null;
    _lastState = null;
    await onProcessGone?.call();
    if (_disposed) return;
    final WebViewEnvironment env;
    if (hosting == WebVideoHosting.windowed) {
      discardWebVideoWindowedEnvironment()?.ignore();
      env = await webVideoWindowedEnvironment();
    } else {
      // 可捕获档单例绑在死前的浏览器进程上：丢掉重建（同目录，cookie 罐不变，不用再抄）。
      discardWebVideoCapturableEnvironment();
      env = await webVideoCapturableEnvironment();
    }
    if (_disposed) return;
    _environment = env;
  }

  /// 在途的 [evaluate] 全部以 null 结束（表面死亡 / 会话释放）。
  void _abandonInflight() {
    final List<Completer<Object?>> inflight = _inflight.toList();
    _inflight.clear();
    for (final Completer<Object?> call in inflight) {
      if (!call.isCompleted) call.complete(null);
    }
  }

  /// 建 WebView 之前的异步准备：注入脚本、宿主档环境。窗口宿主档与 app 内浏览器共享 cookie
  /// 罐，登录态天然一致；可捕获档是独立罐，从共享罐抄一份站点登录态（否则制卡队列重放落到
  /// 站点登录页，BUG-3801），尽力而为、失败只记日志。
  /// 资产缺失 / WebView2 Runtime 缺失会抛（调用方落失败态，不吞）。
  Future<void> prepare({required FushiShortcutRegistry shortcuts}) async {
    final UnmodifiableListView<UserScript> scripts =
        await loadWebVideoUserScripts(
          // 软件 DRM 垫片只在可捕获档有意义；窗口宿主档就是为硬件 DRM 开的。
          softwareDrm: softwareDrm && hosting == WebVideoHosting.builtin,
          keyBridgeScript: webVideoKeyBridgeScript(shortcuts),
          pageLookup: pageLookup,
          // 站点自己的字幕从第一帧起就藏（visibility，DOM 采样 live 轨照读）。
          hideNativeSubtitles: hideNativeSubtitles,
        );
    final WebViewEnvironment env = hosting == WebVideoHosting.windowed
        ? await webVideoWindowedEnvironment()
        : await webVideoCapturableEnvironment();
    if (hosting == WebVideoHosting.builtin) {
      final Uri? site = Uri.tryParse(pageUrl);
      if (site != null && site.host.isNotEmpty) {
        await copyWebVideoLoginCookies(uri: site, to: env);
      }
    }
    final WebAdblockPolicy? policy = adblock;
    _adblock = policy == null ? null : webVideoSurfaceWiring(policy: policy);
    _userScripts = scripts;
    _environment = env;
    browserPrefs?.addListener(_onBrowserPrefsChanged);
  }

  /// 建 WebView 用的设置：播放器必需项 + 浏览器广告拦截（[webVideoSurfaceWiring]）；软件 DRM
  /// 档再去掉 Edg/ 标记（Windows 生效，fork put_UserAgent），否则 Netflix 只试 PlayReady、
  /// 被垫片拒后不回落 Widevine。
  InAppWebViewSettings _surfaceSettings() {
    final InAppWebViewSettings settings =
        _adblock?.settings ?? InAppWebViewSettings();
    enforceWebVideoRequiredSettings(settings);
    if (softwareDrm && hosting == WebVideoHosting.builtin) {
      settings.userAgent = kWebVideoChromeUserAgent;
    }
    return settings;
  }

  /// 建 WebView 时的 document-start 脚本：播放器自己的排前面（垫片 / bridge / glue 的顺序
  /// 约束见 [loadWebVideoUserScripts]），浏览器共享的广告拦截 cosmetic 与页内样式接在后面。
  UnmodifiableListView<UserScript>? _surfaceUserScripts() {
    final UnmodifiableListView<UserScript>? own = _userScripts;
    if (own == null) return null;
    return UnmodifiableListView<UserScript>(<UserScript>[
      ...own,
      ...?_adblock?.userScripts,
      webBrowserPageStyleUserScript(
        platform: _platform,
        textZoom: 100,
        forceDark: _pageDark,
      ),
    ]);
  }

  TargetPlatform get _platform => defaultTargetPlatform;

  /// 当前该不该给页面套网页深色（浏览器偏好 × 网页档，[webVideoPageForceDark]）。内置网页播放器
  /// 整页始终是播放页（受保护视频套滤镜可能变黑），一律不套。
  bool get _pageDark {
    if (!underlay) return false;
    final PreferencesRepository? prefs = browserPrefs;
    return webVideoPageForceDark(
      browserForceDark: prefs != null && webVideoBrowserForceDark(prefs),
      playerMode: _playerMode,
    );
  }

  void _onBrowserPrefsChanged() {
    if (_disposed) return;
    _applyPageStyle();
  }

  /// 网页深色跟上当前状态（浏览器偏好变了 / 档位切了）：换掉以后每个文档的样式脚本并对当前
  /// 文档立即生效（[applyWebBrowserPageStyle]，与浏览器标签页同一段）。
  void _applyPageStyle() {
    final InAppWebViewController? web = _web;
    if (web == null || _disposed) return;
    final bool dark = _pageDark;
    if (_appliedPageDark == dark) return;
    _appliedPageDark = dark;
    unawaited(
      applyWebBrowserPageStyle(
        web,
        platform: _platform,
        textZoom: 100,
        forceDark: dark,
      ).catchError((Object e) {
        ErrorLogService.instance.log('web_video', 'page style: $e');
      }),
    );
  }

  /// 站点权限申请（摄像头 / 麦克风 / 通知 / 剪贴板……）：按浏览器的「网站设置」答，没记住的
  /// 弹同一个框（[resolveWebBrowserPermissionRequest]）；不接浏览器设置时一律拒绝（与 WebView2
  /// 插件在没有 Dart 回调时的默认行为一致）。
  Future<PermissionResponse> _onPermissionRequest(
    BuildContext context,
    PermissionRequest request,
  ) {
    final PreferencesRepository? prefs = browserPrefs;
    if (prefs == null || _disposed) {
      return Future<PermissionResponse>.value(
        PermissionResponse(
          resources: request.resources,
          action: PermissionResponseAction.DENY,
        ),
      );
    }
    return resolveWebBrowserPermissionRequest(
      context: context,
      settings: WebBrowserSiteSettings(prefs),
      request: request,
      platform: _platform,
    );
  }

  /// 站点的 `window.open` / `target=_blank`：与浏览器标签页同一判据（网站设置 `popups` +
  /// 弹窗拦截，[webBrowserNewWindowVerdict]）。播放器页没有标签页，放行的新窗口在本页打开
  /// （与本页接入判据前 Windows 的缺省行为相同）；不放行的经 [declineWebViewNewWindow] 应答
  /// （BUG-5963），默认档下被拦的给「已拦截弹出式窗口」提示。
  Future<bool> _onCreateWindow(
    BuildContext context,
    InAppWebViewController controller,
    CreateWindowAction action,
  ) async {
    final PreferencesRepository? prefs = browserPrefs;
    final Uri? page = Uri.tryParse(mainFrameUrl.value);
    final String? origin = page == null ? null : webBrowserOriginOf(page);
    final WebBrowserPermissionDecision decision =
        prefs == null || origin == null
        ? WebBrowserPermissionDecision.ask
        : WebBrowserSiteSettings(
            prefs,
          ).decision(origin, WebBrowserSitePermission.popups);
    final String raw = action.request.url?.toString() ?? '';
    final Uri? target = raw.isEmpty || raw == 'about:blank'
        ? null
        : Uri.tryParse(raw);
    switch (webBrowserNewWindowVerdict(
      decision: decision,
      hasGesture: action.hasGesture,
      platform: _platform,
    )) {
      case WebBrowserNewWindowVerdict.open:
        if (target != null && !_disposed) {
          await controller.loadUrl(
            urlRequest: URLRequest(url: WebUri.uri(target)),
          );
        }
      case WebBrowserNewWindowVerdict.decline:
        break;
      case WebBrowserNewWindowVerdict.declineAndNotify:
        if (prefs != null && context.mounted) {
          showWebBrowserPopupBlockedNotice(
            context: context,
            prefs: prefs,
            origin: origin,
            target: target,
            open: (Uri url) {
              if (_disposed) return;
              unawaited(
                _web
                    ?.loadUrl(urlRequest: URLRequest(url: WebUri.uri(url)))
                    .catchError((Object _) {}),
              );
            },
          );
        }
    }
    return declineWebViewNewWindow(controller, action);
  }

  /// 在站点页面里执行一条 `window.__fushiWebVideo.*` 表达式（[WebVideoPlatformPlayer.evaluate]
  /// 的实现），返回表达式的值（命令的结果码）。glue 没装上 / WebView 还没建时返回 null；失败记
  /// 日志并返回 null——调用方把 null 当「命令没发出去」。
  ///
  /// 进程死亡时在途的调用以 null 结束（[recoverFromProcessGone]），不会永久挂住。
  Future<Object?> evaluate(String expression) => _tracked(
    (InAppWebViewController web) => web.evaluateJavascript(
      source:
          '(function(){try{return window.__fushiWebVideo&&'
          '($expression);}catch(e){return String(e);}})()',
    ),
  );

  /// [href] 是 YouTube 时，取页面播放器已经缓冲的 `[startMs, endMs)` 音画（glue 的 `pageClip`），
  /// 制卡用它就不必匿名向 YouTube 取流。别的站点、没缓冲到、页面换了视频时返回 null。
  Future<PageMediaClip?> pageMediaClip(
    String href, {
    required int startMs,
    required int endMs,
  }) async {
    final String? videoId = webVideoDirectMineVideoId(href);
    if (videoId == null) return null;
    final Object? raw = await _tracked((InAppWebViewController web) async {
      final CallAsyncJavaScriptResult? r = await web.callAsyncJavaScript(
        functionBody:
            'return window.__fushiWebVideo'
            ' ? await window.__fushiWebVideo.pageClip(id, startMs, endMs) : "";',
        arguments: <String, dynamic>{
          'id': videoId,
          'startMs': startMs,
          'endMs': endMs,
        },
      );
      if (r?.error != null) throw StateError('pageClip: ${r!.error}');
      return r?.value;
    });
    if (raw is! String || raw.isEmpty) return null;
    try {
      return PageMediaClip.fromJson(jsonDecode(raw));
    } on FormatException {
      return null;
    }
  }

  /// 跑一次页面调用，进程死亡时以 null 结束（[recoverFromProcessGone]）；失败记日志返回 null。
  Future<Object?> _tracked(
    Future<Object?> Function(InAppWebViewController web) run,
  ) async {
    final InAppWebViewController? web = _web;
    if (web == null || _disposed) return null;
    final Completer<Object?> call = Completer<Object?>();
    _inflight.add(call);
    run(web).then(
      (Object? value) {
        if (!call.isCompleted) call.complete(value);
      },
      onError: (Object e, StackTrace st) {
        if (!call.isCompleted) call.completeError(e, st);
      },
    );
    try {
      return await call.future;
    } catch (e) {
      ErrorLogService.instance.log(
        'web_video',
        'evaluateJavascript failed: $e',
      );
      return null;
    } finally {
      _inflight.remove(call);
    }
  }

  /// 页面里这个 WebView 读 [url] 时会带的 Cookie（本会话的 WebView 环境就是站点登录态所在的
  /// cookie 罐），拼成 `Cookie` 请求头的值；没有 cookie 为空串。字幕生成在 app 外（ffmpeg）
  /// 拉站点媒体时带上它，与页面自己的请求同一身份。读不出来时抛错（由调用方报给用户）。
  Future<String> cookieHeaderFor(String url) async {
    final List<Cookie> cookies = await CookieManager.instance(
      webViewEnvironment: _environment,
    ).getCookies(url: WebUri(url));
    return webVideoCookieHeader(<(String, String)>[
      for (final Cookie c in cookies) (c.name, '${c.value ?? ''}'),
    ]);
  }

  /// 截整个 WebView 表面（CDP 截图）。只对可捕获档（[WebVideoHosting.builtin]）有意义：窗口宿主档
  /// 的硬件 DRM 画面截出来是黑的。播放器档的页面只留铺满的 `<video>`，截表面就是截画面。没有
  /// 表面 / 超时 / 失败返回 null（失败记诊断日志）。
  Future<Uint8List?> captureSurface({required bool png}) async {
    final InAppWebViewController? web = _web;
    if (web == null || _disposed) return null;
    try {
      return await web
          .takeScreenshot(
            screenshotConfiguration: ScreenshotConfiguration(
              compressFormat: png ? CompressFormat.PNG : CompressFormat.JPEG,
              quality: 90,
            ),
          )
          .timeout(const Duration(seconds: 4));
    } catch (e) {
      ErrorLogService.instance.logDiagnostic(
        'web_video',
        'surface capture: $e',
      );
      return null;
    }
  }

  /// 原样求值（诊断 / 集成测试读页面状态），返回结果的字符串形式。
  Future<String?> evaluateRaw(String source) async {
    final InAppWebViewController? web = _web;
    if (web == null || _disposed) return null;
    final Object? r = await web.evaluateJavascript(source: source);
    return r?.toString();
  }

  Future<void> loadUrl(String url) async {
    final InAppWebViewController? web = _web;
    if (web == null || _disposed) return;
    await web.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
  }

  /// 主框架换了地址（开始加载 / 加载完 / 单页应用改了历史）：null 不覆盖已知地址。
  void _onMainFrameUrl(String? url) {
    if (_disposed || url == null) return;
    mainFrameUrl.value = url;
  }

  /// 已采到的字幕轨整轨重投（换了书身份后 cue 的 bookKey 要跟着换）。
  Future<void> replayCues() => evaluate('window.__fushiWebVideo.replayCues()');

  /// YouTube 画质目标高度（设置「YouTube 画质」，0 = 自动 = 可用最高档）。每次进只留画面
  /// 都随 [setVideoOnly] 带下去：整页导航后 glue 是新文档、状态从头来。
  int qualityTargetHeight = 0;

  Future<void> setVideoOnly(bool on) => evaluate(
    'window.__fushiWebVideo.setVideoOnly($on, $qualityTargetHeight)',
  );

  /// 播放中改画质目标：记下（之后的 [setVideoOnly] 带它），并让页面当场重选。
  Future<void> setQualityTarget(int height) {
    qualityTargetHeight = height < 0 ? 0 : height;
    return evaluate(
      'window.__fushiWebVideo.setQualityTarget($qualityTargetHeight)',
    );
  }

  Future<void> setPlayerChromeHidden(bool hidden) =>
      evaluate('window.__fushiWebVideo.setPlayerChromeHidden($hidden)');

  Future<void> setNativeSubtitlesHidden(bool hidden) =>
      evaluate('window.__fushiWebVideo.setNativeSubtitlesHidden($hidden)');

  /// 底层合成下的输入归属：播放器档时 WebView2 子窗口不收输入（命中测试跳过它，点击 / 滚轮 /
  /// 触摸落到上面的 Flutter 播放器），站点控制条藏起来、页面只留画面；观看页还没有视频或被站点
  /// 弹层打断（年龄确认、「还在看吗」）时还给 WebView、整页原样让用户点掉。选集 / 登录不在这里
  /// ——离开观看页播放器层就关掉、回浏览器。站内换集（SPA）可能换了 video 元素：[videoChanged]
  /// 时重新标记。
  void syncInput({required bool playerMode, bool videoChanged = false}) {
    final bool changed = playerMode != _playerMode;
    _playerMode = playerMode;
    _applyInputEnabled();
    if (changed || (videoChanged && playerMode)) _applyPageMode();
    // 播放器档不套网页深色（受保护视频套滤镜可能变黑），回网页档再按浏览器偏好套回来。
    if (changed) _applyPageStyle();
  }

  /// 本页路由是不是被别的路由盖住了（[_covered]）。
  void setCovered(bool covered) {
    if (!underlay || covered == _covered) return;
    _covered = covered;
    _applyInputEnabled();
  }

  /// 画在网页上面、要自己接鼠标的 Flutter 区域（悬浮球等，相对 WebView 左上角的逻辑 px）：
  /// 从 WebView2 子窗口上挖掉，点击落到上面的 Flutter 控件。
  void setInputExclusions(List<UnderlayInputExclusion> exclusions) {
    if (!underlay || listEquals(exclusions, _exclusions)) return;
    _exclusions = List<UnderlayInputExclusion>.unmodifiable(exclusions);
    _applyInputExclusions();
  }

  void _applyInputExclusions() {
    final Object? viewId = _viewId;
    if (!underlay || viewId == null || _disposed) return;
    if (!webVideoPlatformViewChannelSupported) return;
    if (_sentExclusions != null && listEquals(_sentExclusions, _exclusions)) {
      return;
    }
    _sentExclusions = _exclusions;
    unawaited(
      invokeWebVideoPlatformView<bool>(
        viewId,
        kWebVideoSetWindowedInputExclusionsMethod,
        <List<double>>[
          for (final UnderlayInputExclusion e in _exclusions)
            <double>[
              e.rect.left,
              e.rect.top,
              e.rect.right,
              e.rect.bottom,
              e.radius,
            ],
        ],
      ).catchError((Object e) {
        ErrorLogService.instance.log('web_video', 'input exclusions: $e');
        return false;
      }),
    );
  }

  void _applyInputEnabled() {
    final Object? viewId = _viewId;
    if (!underlay || viewId == null || _disposed) return;
    if (!webVideoPlatformViewChannelSupported) return;
    final bool enabled = !_playerMode && !_covered;
    if (_inputEnabled == enabled) return;
    _inputEnabled = enabled;
    unawaited(
      invokeWebVideoPlatformView<bool>(
        viewId,
        kWebVideoSetWindowedInputEnabledMethod,
        enabled,
      ).catchError((Object e) {
        ErrorLogService.instance.log('web_video', 'input passthrough: $e');
        return false;
      }),
    );
  }

  /// 页面模式（只留画面 + 藏站点控制条）跟随 [_playerMode]；`<style>` 属于当前文档，
  /// 整页导航后要重挂（[_onLoadStop]）。
  void _applyPageMode() {
    unawaited(setPlayerChromeHidden(_playerMode));
    unawaited(setVideoOnly(_playerMode));
  }

  void _onWebViewCreated(InAppWebViewController controller) {
    _web = controller;
    _viewId = controller.platform.id;
    // 新建（含渲染进程死亡后重建）的 WebView：输入状态从头同步。
    _inputEnabled = null;
    _applyInputEnabled();
    _sentExclusions = null;
    _applyInputExclusions();
    _adblock?.onWebViewCreated(controller);
    // 建时的样式脚本按建 WebView 那一刻的状态生成（[_surfaceUserScripts]）；之后的变化从这里跟。
    _appliedPageDark = _pageDark;
    controller.addJavaScriptHandler(
      handlerName: kWebVideoJsHandler,
      callback: limitWebPayload(
        kWebVideoJsHandler,
        kWebPayloadLargeMaxChars,
        _onJsMessage,
      ),
    );
    controller.addJavaScriptHandler(
      handlerName: kWebVideoKeyBridgeHandler,
      callback: limitWebPayload(
        kWebVideoKeyBridgeHandler,
        kWebPayloadTinyMaxChars,
        (List<dynamic> args) {
          if (args.isNotEmpty) onKeyToken?.call(args.first.toString());
          return null;
        },
      ),
    );
    onSurfaceCreated?.call(controller);
  }

  void _onLoadStop() {
    _popupKeySync.documentReady();
    unawaited(
      evaluateRaw(
        hoverLookupModifierJs(
          hoverLookupModifier?.call() ?? HoverLookupModifier.shift,
        ),
      ).catchError((Object _) => null),
    );
    unawaited(evaluate('window.__fushiWebVideo.replayCues()'));
    if (_playerMode) _applyPageMode();
    onDocumentReady?.call();
  }

  Future<Object?> _onJsMessage(List<dynamic> args) async {
    if (_disposed || args.isEmpty || args.first is! Map) return null;
    final Map<dynamic, dynamic> msg = args.first as Map<dynamic, dynamic>;
    switch (msg['type']) {
      case 'track':
        final WebVideoTrack? track = parseWebVideoTrackPayload(
          msg,
          bookUid: bookUid,
        );
        if (track != null) onTrack?.call(track);
      case 'pageLookup':
        final WebVideoLookupRequest? request = parseWebVideoLookupPayload(msg);
        if (request != null) onPageLookup?.call(request);
      case 'state':
        final WebVideoPlaybackState? state = parseWebVideoStatePayload(
          msg,
          webViewUrl: mainFrameUrl.value,
        );
        if (state != null) {
          _lastState = state;
          onState?.call(state);
        }
      case 'seekDone':
        final WebVideoSeekDone? done = parseWebVideoSeekDonePayload(msg);
        if (done != null) onSeekDone?.call(done);
      case 'trackFailed':
        final String? key = parseWebVideoTrackFailedKey(msg);
        if (key != null) {
          ErrorLogService.instance.log(
            'web_video',
            'site subtitle track capture failed: $key ${msg['err'] ?? ''}',
          );
          onTrackFailed?.call(key);
        }
      case 'cmdFailed':
        final String command = (msg['cmd'] ?? '').toString();
        final String error = (msg['err'] ?? '').toString();
        ErrorLogService.instance.log(
          'web_video',
          'page command $command failed: $error',
        );
        onCommandFailed?.call(command, error);
      case 'nfMeta':
        final String movieId = (msg['movieId'] ?? '').toString();
        if (msg['ok'] == true && msg['text'] is String) {
          onNetflixMetadata?.call(movieId, msg['text'] as String, '');
        } else {
          final String error = (msg['err'] ?? '').toString();
          ErrorLogService.instance.log(
            'web_video',
            'netflix metadata $movieId failed: $error',
          );
          onNetflixMetadata?.call(movieId, null, error);
        }
    }
    return null;
  }

  void dispose() {
    // 不抄登录态：本会话的窗口宿主档就住在共享 cookie 罐里（与 app 内浏览器同一个罐），在这里
    // 登录 / 退出登录浏览器当场可见。BUG-4818：从前这里把可捕获档罐（内置档）的 cookie 抄进
    // 共享罐，那是上一次开内置档页时的旧值，会盖掉共享罐里更新的会话。
    _disposed = true;
    _popupKeySync.dispose();
    _abandonInflight();
    browserPrefs?.removeListener(_onBrowserPrefsChanged);
    mainFrameUrl.dispose();
    _web = null;
    _viewId = null;
    onSurfaceCreated = null;
    onDocumentReady = null;
    onProcessGone = null;
    onTrack = null;
    onState = null;
    onKeyToken = null;
    onPageLookup = null;
    onSeekDone = null;
    onTrackFailed = null;
    onCommandFailed = null;
    onNetflixMetadata = null;
  }
}

/// [WebVideoSession] 的 WebView：页面把它放在视频区最底层、给一个稳定 key（登录页在有视频
/// 之前就要能用，加载 / 就绪分支切换不能把它重建掉）。渲染进程死亡按 [WebViewDeathGuard]
/// 换代重建；会话没准备好时是空盒。
class WebVideoSurface extends StatefulWidget {
  const WebVideoSurface({required this.session, super.key});

  final WebVideoSession session;

  @override
  State<WebVideoSurface> createState() => _WebVideoSurfaceState();
}

class _WebVideoSurfaceState extends State<WebVideoSurface>
    with StateResourceScope<WebVideoSurface> {
  @override
  void initState() {
    super.initState();
    listenTo(underlayInputExclusions, _syncExclusions);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 对话框 / 菜单 / 新页盖在本页上面时网页整个不收输入（它们画在网页上面）。
    widget.session.setCovered(!(ModalRoute.of(context)?.isCurrent ?? true));
  }

  @override
  void didUpdateWidget(WebVideoSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) _syncExclusions();
  }

  /// 全局区域 → 相对本 WebView 左上角（与原生 setPosition 同一套逻辑坐标），只留压在网页上的。
  void _syncExclusions() {
    final RenderObject? box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final Offset origin = box.localToGlobal(Offset.zero);
    final Rect bounds = Offset.zero & box.size;
    widget.session.setInputExclusions(<UnderlayInputExclusion>[
      for (final UnderlayInputExclusion e in underlayInputExclusions.value)
        if (e.rect.shift(-origin).overlaps(bounds))
          UnderlayInputExclusion(e.rect.shift(-origin), e.radius),
    ]);
  }

  late final WebViewDeathGuard _deathGuard = WebViewDeathGuard(
    surface: widget.session.underlay ? 'web_video_underlay' : 'web_video',
    flushBeforeRebuild: widget.session.recoverFromProcessGone,
    afterRebuild: () {
      if (mounted) setState(() {});
    },
    reporter: (String surface, String message) =>
        ErrorLogService.instance.log('web_video', '$surface: $message'),
  );

  @override
  Widget build(BuildContext context) {
    final WebVideoSession session = widget.session;
    // 本视图换了位置 / 尺寸（网页档 ↔ 播放器档的顶部让位）而全局区域没变时也要重算。
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      if (mounted) _syncExclusions();
    });
    if (!session.isReady) return const SizedBox.shrink();
    return KeyedSubtree(
      key: _deathGuard.rebuildKey,
      child: InAppWebView(
        webViewEnvironment: session._environment,
        initialUrlRequest: URLRequest(url: WebUri(session.surfaceUrl)),
        // 播放器必需项 + 浏览器共享的站点设置（广告拦截 / 网页深色 / 网站设置权限，见
        // `web_video_browser_settings.dart`）。
        initialUserScripts: session._surfaceUserScripts(),
        initialSettings: session._surfaceSettings(),
        shouldInterceptRequest: session._adblock?.shouldInterceptRequest,
        onWebViewCreated: session._onWebViewCreated,
        onLoadStart: (InAppWebViewController _, WebUri? url) {
          session._adblock?.onLoadStart(url);
          session._onMainFrameUrl(url?.toString());
        },
        onPermissionRequest:
            (InAppWebViewController _, PermissionRequest request) =>
                session._onPermissionRequest(context, request),
        onCreateWindow:
            (InAppWebViewController controller, CreateWindowAction action) =>
                session._onCreateWindow(context, controller, action),
        onLoadStop: (InAppWebViewController _, WebUri? url) {
          session._onMainFrameUrl(url?.toString());
          session._onLoadStop();
        },
        onUpdateVisitedHistory:
            (InAppWebViewController _, WebUri? url, bool? __) {
              session._adblock?.onUpdateVisitedHistory(url);
              session._onMainFrameUrl(url?.toString());
            },
        onWebContentProcessDidTerminate: (InAppWebViewController _) =>
            unawaited(_deathGuard.handleWebContentTerminated()),
        onRenderProcessGone:
            (InAppWebViewController _, RenderProcessGoneDetail detail) =>
                unawaited(
                  _deathGuard.handleDeath(
                    didCrash: detail.didCrash,
                    rendererPriorityAtExit: detail.rendererPriorityAtExit,
                  ),
                ),
      ),
    );
  }
}
