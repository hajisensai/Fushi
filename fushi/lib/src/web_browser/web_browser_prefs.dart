import 'package:fushi_core/fushi_core.dart'
    show PrefKey, PrefKeyDef, PrefKind, PrefPolicy, rawPrefAccess;
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/media/greader/greader_service.dart'
    show kGReaderAccountPref, kGReaderCachePref, kGReaderPendingPref;

/// 浏览器的设备本地偏好（不进备份 / 同步 / Profile）。读写一律走这里的函数，
/// 设置页、浏览页、标签页 WebView 共用同一份键与默认值。

/// 宽窗口（≥ `kWebBrowserChromeTopMinWidth`）下标签页摆在哪。值名即持久化值。
enum WebBrowserTabStyle {
  /// 左侧页面栏（竖排标签页 + 书签 / 历史 / 下载入口）。默认（用户 2026-10-23 拍板）。
  sidebar,

  /// 地址栏上方一排横向标签。
  topStrip;

  static WebBrowserTabStyle fromName(Object? name) =>
      WebBrowserTabStyle.values.firstWhere(
        (WebBrowserTabStyle s) => s.name == name,
        orElse: () => WebBrowserTabStyle.sidebar,
      );
}

const String kWebBrowserRssSourcesPref = 'web_browser_rss_sources';
const String kWebBrowserTabStylePref = 'web_browser_tab_style';
const String kWebBrowserSidebarOpenPref = 'web_browser_sidebar_open';
const String kWebBrowserCollapseOnScrollPref =
    'web_browser_collapse_toolbar_on_scroll';
const String kWebBrowserForceDarkPref = 'web_browser_force_dark';
const String kWebBrowserDesktopModeDefaultPref =
    'web_browser_desktop_mode_default';
const String kWebBrowserRestoreTabsPref = 'web_browser_restore_tabs';
const String kWebBrowserPullToRefreshPref = 'web_browser_pull_to_refresh';
const String kWebBrowserFullscreenTakeoverPref =
    'web_browser_fullscreen_takeover';
const String kWebBrowserFullscreenAutoRotatePref =
    'web_browser_fullscreen_auto_rotate';

/// 默认值（设置页 `defaultValue` 与读取端共用）。
const WebBrowserTabStyle kWebBrowserTabStyleDefault =
    WebBrowserTabStyle.sidebar;
const bool kWebBrowserSidebarOpenDefault = true;
const bool kWebBrowserCollapseOnScrollDefault = true;
const bool kWebBrowserForceDarkDefault = false;
const bool kWebBrowserDesktopModeDefaultDefault = false;
const bool kWebBrowserRestoreTabsDefault = true;

/// 默认开：与此前行为一致（手机上一直能下拉刷新），关掉是用户嫌误触时的选择
/// （反馈 wegu0vewts）。
const bool kWebBrowserPullToRefreshDefault = true;

/// 默认开（2026-11-20 用户拍板）：网站的全屏请求改由 Fushi 接管（页内伪全屏），
/// iPhone 不再掉进系统播放器丢掉 Fushi 字幕 / 查词。关掉 = 交还原生全屏（要系统
/// 画中画 / AirPlay 的人用）。
const bool kWebBrowserFullscreenTakeoverDefault = true;

/// 默认开：全屏横视频时自动转横屏；关掉后竖着拿手机就是「上视频、下字幕列表」分屏。
const bool kWebBrowserFullscreenAutoRotateDefault = true;

@rawPrefAccess
bool _readBool(PrefStore prefs, String key, bool fallback) {
  final Object? raw = prefs.getPref(key, defaultValue: fallback);
  return raw is bool ? raw : fallback;
}

WebBrowserTabStyle webBrowserTabStyle(PrefStore prefs) =>
    WebBrowserTabStyle.fromName(prefs.getPref(kWebBrowserTabStylePref));

Future<void> setWebBrowserTabStyle(PrefStore prefs, WebBrowserTabStyle style) =>
    prefs.setPref(kWebBrowserTabStylePref, style.name);

/// 侧边栏模式下侧边栏是否展开（记住开关状态）。
bool webBrowserSidebarOpen(PrefStore prefs) =>
    _readBool(prefs, kWebBrowserSidebarOpenPref, kWebBrowserSidebarOpenDefault);

Future<void> setWebBrowserSidebarOpen(PrefStore prefs, bool open) =>
    prefs.setPref(kWebBrowserSidebarOpenPref, open);

/// 手机上往下滚网页时把工具栏收成小地址条。
bool webBrowserCollapseOnScroll(PrefStore prefs) => _readBool(
  prefs,
  kWebBrowserCollapseOnScrollPref,
  kWebBrowserCollapseOnScrollDefault,
);

Future<void> setWebBrowserCollapseOnScroll(PrefStore prefs, bool value) =>
    prefs.setPref(kWebBrowserCollapseOnScrollPref, value);

/// 网页深色模式（标签页 WebView 读它决定是否强制深色）。
bool webBrowserForceDark(PrefStore prefs) =>
    _readBool(prefs, kWebBrowserForceDarkPref, kWebBrowserForceDarkDefault);

Future<void> setWebBrowserForceDark(PrefStore prefs, bool value) =>
    prefs.setPref(kWebBrowserForceDarkPref, value);

/// 新标签页默认打开桌面版网页。
bool webBrowserDesktopModeDefault(PrefStore prefs) => _readBool(
  prefs,
  kWebBrowserDesktopModeDefaultPref,
  kWebBrowserDesktopModeDefaultDefault,
);

Future<void> setWebBrowserDesktopModeDefault(PrefStore prefs, bool value) =>
    prefs.setPref(kWebBrowserDesktopModeDefaultPref, value);

/// 重启后恢复上次的（非无痕）标签页。
bool webBrowserRestoreTabs(PrefStore prefs) =>
    _readBool(prefs, kWebBrowserRestoreTabsPref, kWebBrowserRestoreTabsDefault);

Future<void> setWebBrowserRestoreTabs(PrefStore prefs, bool value) =>
    prefs.setPref(kWebBrowserRestoreTabsPref, value);

/// 手机（Android / iOS）上在网页顶部下拉刷新。标签页 WebView 监听偏好变化，开关
/// 即时生效，不用重开标签页。
bool webBrowserPullToRefresh(PrefStore prefs) => _readBool(
  prefs,
  kWebBrowserPullToRefreshPref,
  kWebBrowserPullToRefreshDefault,
);

Future<void> setWebBrowserPullToRefresh(PrefStore prefs, bool value) =>
    prefs.setPref(kWebBrowserPullToRefreshPref, value);

/// 网页全屏由 Fushi 接管（见 [kWebBrowserFullscreenTakeoverDefault]）。标签页
/// WebView 监听偏好变化换掉全屏脚本，刷新网页后生效。
bool webBrowserFullscreenTakeover(PrefStore prefs) => _readBool(
  prefs,
  kWebBrowserFullscreenTakeoverPref,
  kWebBrowserFullscreenTakeoverDefault,
);

Future<void> setWebBrowserFullscreenTakeover(PrefStore prefs, bool value) =>
    prefs.setPref(kWebBrowserFullscreenTakeoverPref, value);

/// 全屏横视频时自动转横屏（见 [kWebBrowserFullscreenAutoRotateDefault]）。
bool webBrowserFullscreenAutoRotate(PrefStore prefs) => _readBool(
  prefs,
  kWebBrowserFullscreenAutoRotatePref,
  kWebBrowserFullscreenAutoRotateDefault,
);

Future<void> setWebBrowserFullscreenAutoRotate(PrefStore prefs, bool value) =>
    prefs.setPref(kWebBrowserFullscreenAutoRotatePref, value);

/// 浏览器偏好键的登记：设备本地（按这台设备的屏幕与习惯调），不进备份 / 同步 /
/// Profile 快照。功能插件的键用字面量登记，免得本文件反向依赖各功能目录。
final List<PrefKeyDef> kWebBrowserPrefKeyDefs = <PrefKeyDef>[
  PrefKey.untyped(
    kWebBrowserRssSourcesPref,
    policy: PrefPolicy.local,
    kind: PrefKind.state,
  ),
  // RSS 聚合服务的登录信息：密码与会话令牌。
  PrefKey.untyped(
    kGReaderAccountPref,
    policy: PrefPolicy.localCredential,
    kind: PrefKind.state,
  ),
  PrefKey.untyped(
    kGReaderCachePref,
    policy: PrefPolicy.local,
    kind: PrefKind.state,
  ),
  PrefKey.untyped(
    kGReaderPendingPref,
    policy: PrefPolicy.local,
    kind: PrefKind.state,
  ),
  PrefKey.untyped(
    kWebBrowserTabStylePref,
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    kWebBrowserSidebarOpenPref,
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    kWebBrowserCollapseOnScrollPref,
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    kWebBrowserForceDarkPref,
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    kWebBrowserDesktopModeDefaultPref,
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    kWebBrowserRestoreTabsPref,
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    kWebBrowserPullToRefreshPref,
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    kWebBrowserFullscreenTakeoverPref,
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    kWebBrowserFullscreenAutoRotatePref,
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  // 已删除的「整页注音」「生词高亮」开关：不再读写，存量值仍不进备份 / 同步。
  PrefKey.untyped(
    'web_browser_furigana',
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'web_browser_known_words',
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  // web_browser_sites.dart（当前搜索引擎、自定义引擎）。
  PrefKey.untyped(
    'web_browser_search_engine',
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'web_browser_custom_search_engines',
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  // data/web_browser_site_settings.dart（按站点的权限决定）。
  PrefKey.untyped(
    'web_browser_site_permissions',
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  // 已删除的 features/youtube_subtitles 开关：不再读写，存量值仍不进备份 / 同步。
  PrefKey.untyped(
    'web_browser_youtube_subtitles',
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  // features/extension_host（扩展脚本的 chrome.storage.local）。
  PrefKey.untyped(
    'web_browser_extension_storage',
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
];
