/// 浏览器扩展域服务（F7 第二轮：从 AppModel 拆出）：Fushi API（yomitan-api）server 生命周期
/// （起停 / 改端口 / 配置变更 / 播种 key / 安装助手「装完即用」）、扩展端点核心
/// [FushiExtensionApiCore]、抓图取词 OCR 会话、网页视频沉浸桥、扩展弹窗主题变量与词典 CSS
/// （含按配置视图）、扩展副本刷新与内置指纹、探活 / 自报版本、新手引导试用页。
///
/// 宿主（AppModel）经 [BrowserExtensionContext] 给出这一代的连接 / 偏好，以及只有它拿得到的
/// 东西：查词弹窗外观的输入（查词域状态）、远端查词 / 制卡 / 历史服务、字体目录、OCR 引擎装配。
/// 本文件不 import AppModel（`import_cycle_guard_test`）。
library;

import 'dart:async';

import 'package:fushi/src/sync/host_remote_service_factory.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:fushi/src/models/download_center.dart';
import 'package:fushi/src/sync/extension_font_api.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/popup_theme_css.dart';
import 'package:fushi/src/startup/database_session.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/srs/ankiconnect/srs_ankiconnect_endpoint.dart';
import 'package:fushi/src/lookup/browser_extension_installer.dart';
import 'package:fushi/src/lookup/lookup_popup_settings_port.dart';
import 'package:fushi/src/lookup/lookup_word_audio_entries.dart';
import 'package:fushi_engine/dictionary/effective_lookup_size.dart';
import 'package:fushi/src/lookup/overlay_stat_source.dart';
import 'package:fushi/src/lookup/popup_display_settings.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/media/manga/reader/manga_stream_ocr_types.dart'
    show MangaStreamOcrSetup;
import 'package:fushi/src/media/video/browser_video_study_bridge.dart';
import 'package:fushi/src/models/theme_notifier.dart' show ThemeNotifier;
import 'package:fushi/src/media/favorites/web_video_favorite.dart'
    show ExtensionVideoFavoriteRequest, handleExtensionVideoFavorite;
import 'package:fushi_engine/sync/extension_popup_appearance.dart'
    show extensionPopupZoom;
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi_engine/sync/fushi_remote_api_handlers.dart'
    show RemotePopupDictionaryCss, remoteLookupColorSchemeOf;
import 'package:fushi/src/onboarding/onboarding_sample_text.dart';
import 'package:fushi/src/sync/browser_extension_test_page.dart';
import 'package:fushi/src/sync/fushi_api_server.dart';
import 'package:fushi/src/sync/extension_profile_api.dart'
    show ExtensionProfileApi;
import 'package:fushi/src/profile/profile_settings_view.dart';
import 'package:fushi/src/sync/fushi_api_server_manager.dart';
import 'package:fushi/src/sync/fushi_extension_api_core.dart';
import 'package:fushi/src/sync/extension_image_ocr_service.dart';

/// 浏览器扩展查词弹窗外观的全部设置输入：App 当前生效的一份，或浏览器扩展所选配置的只读
/// 视图（反馈 biLEesNqWb）。两条路走同一个变量表构造（[BrowserExtensionHost] 里），不各写一份。
typedef PopupAppearanceInputs = ({
  ThemeNotifier theme,
  int dictionaryColumns,
  double dictionaryFontSize,
  LookupSize popupSize,
  bool swipeToClose,
  double lookupAudioVolumeGain,
  double wheelSpeed,
  bool instantScroll,
  double instantScrollWheelStep,
  PopupDisplaySnapshot displayPrefs,
  bool einkMode,
  Color? overrideDictionaryColor,
});

/// 浏览器扩展查词弹窗「CSS 尾段」的全部输入（BUG-1718）：词典包自带样式、全局 / 单典自定义
/// CSS、词典改名、词典字体（`@font-face` 结构化列表、语言分流字体链、词典释义语言）。
typedef PopupDictionaryCssInputs = ({
  Map<String, String> styles,
  String globalCss,
  Map<String, String> customCss,
  Map<String, String> displayNames,
  List<Map<String, String>> fontFaces,
  String fontCss,
  Map<String, String> fontLanguages,
});

/// 查词弹窗外观 / 词典 CSS 输入的来源（弹窗入口域 `PopupDictionaryEntry` 实现）：浏览器扩展
/// 下发主题变量与 CSS 尾段时按它组装，与 in-app 弹窗注入同源。
abstract interface class PopupDictionaryStyleSource {
  /// App 当前生效的查词弹窗外观输入。
  PopupAppearanceInputs activePopupAppearance();

  /// 按浏览器扩展所选的**非激活**配置算的查词弹窗外观输入。
  PopupAppearanceInputs popupAppearanceForView(ProfileSettingsView view);

  /// App 当前生效的弹窗词典 CSS 输入。
  PopupDictionaryCssInputs activePopupDictionaryCssInputs();

  /// 按浏览器扩展所选的**非激活**配置算的弹窗词典 CSS 输入。
  PopupDictionaryCssInputs popupDictionaryCssInputsForView(
    ProfileSettingsView view,
  );
}

/// [BrowserExtensionHost] 对宿主（AppModel）的最小接口：每次用到时现读（不在构造时绑定某一代）。
abstract interface class BrowserExtensionContext {
  /// 当前这一代的连接。
  FushiDatabase get database;

  /// 当前这一代的偏好仓库。
  PreferencesRepository get prefsRepo;

  /// 已装词典（试用页按词头语言挑例句）。
  DictionaryRepository get dictRepo;

  /// 模块开关（浏览器扩展副本只在「网页」模块开着时改写）。
  ModuleVisibility get moduleVisibility;

  /// 进程级常驻服务的生命周期（抓图取词 OCR 会话登记在这里）。
  ResourceScope get processLifetime;

  /// 下载中心（在线字幕来源 registry 与视频页「找字幕」同一批）。
  DownloadCenter get downloadCenter;

  /// 每一代关库前要等的收尾（网页视频沉浸桥封段落库）。
  void addDatabaseCloseQuiescer(Future<void> Function() quiesce);

  /// 查词弹窗外观 / 词典 CSS 的输入（弹窗入口域，与 in-app 弹窗注入同源）。
  PopupDictionaryStyleSource get popupDictionary;

  /// 扩展查词 / 制卡 / 查词历史用的远端服务工厂（互联域，与互联 server 同一套实现）。
  HostRemoteServiceFactory get syncHost;

  /// 已启用的单词音频源（随查词响应下发）。
  List<String> get enabledAudioSources;

  /// 本次查词语言（`AppModel.effectiveLookupLanguage`）：TTS 兜底声音没手动设过时按它
  /// 取出厂值（英语 = 系统语音），决定查词响应里有没有兜底项。
  String? effectiveLookupLanguage({
    String? requested,
    PreferencesRepository? prefs,
  });

  /// 「查词后自动朗读」全局偏好（与 app 内弹窗同一真相源）。
  bool get autoReadOnLookup;

  /// 复习（SRS）扩展端点；复习模块关着时为 null。
  SrsExtensionApi? get currentSrsExtensionApi;

  /// 扩展字体端点（字体真源是 app 字体目录）。
  ExtensionFontApi get browserExtensionFontApi;

  /// 抓图取词的引擎装配（要 Navigator context 与漫画 OCR 引擎表，在宿主上）。
  Future<MangaStreamOcrSetup> prepareExtensionImageOcr(String workDirPath);
}

/// 浏览器扩展域服务本体；见文件头。状态经各自的 [ValueNotifier] / 现读 getter 暴露，本类不
/// 广播通知。
class BrowserExtensionHost {
  BrowserExtensionHost(this._context);

  final BrowserExtensionContext _context;

  PreferencesRepository get _prefs => _context.prefsRepo;

  /// BUG-1718：查词弹窗「CSS 尾段」供给器——词典包自带 CSS + 用户全局 / 单典自定义 CSS，
  /// 随查词响应按 revision 门控下发给浏览器扩展弹窗。三镜像消费方是同一份 `popup.js`，
  /// 不得只喂其中一处。
  ///
  /// 实例按数据源缓存，避免在查词热路径上重复哈希数百 KB 的词典 CSS：词典自带样式按
  /// **map 身份** 判——引擎快照只在词典集合变化时整体换新实例；用户自定义 CSS（每次读偏好都
  /// 重新 jsonDecode，身份必变但体量极小）按 **内容** 判。任一变化即重建实例 ⇒ 新 revision
  /// ⇒ 扩展下次查词全量取一次。
  RemotePopupDictionaryCss? _popupCss;

  RemotePopupDictionaryCss browserExtensionPopupDictionaryCss() =>
      _popupCss = _popupDictionaryCssReusing(
        _popupCss,
        _context.popupDictionary.activePopupDictionaryCssInputs(),
      );

  /// 反馈 biLEesNqWb：[browserExtensionPopupDictionaryCss] 按浏览器扩展所选的**非激活**
  /// 配置算。按配置各留一份实例，内容不变时 revision 不变，扩展不重复拉。
  RemotePopupDictionaryCss browserExtensionPopupDictionaryCssForView(
    ProfileSettingsView view,
  ) {
    final RemotePopupDictionaryCss css = _popupDictionaryCssReusing(
      _popupCssByProfile[view.profileId],
      _context.popupDictionary.popupDictionaryCssInputsForView(view),
    );
    _popupCssByProfile[view.profileId] = css;
    return css;
  }

  /// 按配置 id 留的 [browserExtensionPopupDictionaryCssForView] 实例。
  final Map<int, RemotePopupDictionaryCss> _popupCssByProfile =
      <int, RemotePopupDictionaryCss>{};

  /// 输入与 [cached] 完全相同就复用它（revision 不变），否则建新实例。
  static RemotePopupDictionaryCss _popupDictionaryCssReusing(
    RemotePopupDictionaryCss? cached,
    PopupDictionaryCssInputs inputs,
  ) {
    if (cached != null &&
        identical(cached.dictionaryStyles, inputs.styles) &&
        cached.globalDictCss == inputs.globalCss &&
        _sameStringMap(cached.customDictCss, inputs.customCss) &&
        _sameStringMap(cached.dictionaryDisplayNames, inputs.displayNames) &&
        identical(cached.dictionaryFontFaces, inputs.fontFaces) &&
        cached.dictionaryFontCss == inputs.fontCss) {
      return cached;
    }
    return RemotePopupDictionaryCss(
      dictionaryStyles: inputs.styles,
      globalDictCss: inputs.globalCss,
      customDictCss: inputs.customCss,
      dictionaryDisplayNames: inputs.displayNames,
      dictionaryFontFaces: inputs.fontFaces,
      dictionaryFontCss: inputs.fontCss,
      dictionaryLanguages: inputs.fontLanguages,
    );
  }

  static bool _sameStringMap(Map<String, String> a, Map<String, String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final MapEntry<String, String> e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }

  /// BUG-530：当前 app 主题（MD3 ColorScheme）的关键色 + 查词弹窗尺寸/列数/字号配置，作为
  /// CSS 变量喂给浏览器扩展的查词弹窗（经查词响应的 `theme` 字段下发，改主题/配置即生效，无需
  /// 重装扩展）。内容 content.js 把每一项 `setProperty` 到 `#entries-container` 上，popup.css
  /// 用 `var(...)` 消费：`--md-*` 上色、`--fushi-popup-max-width/height` 定弹窗盒、
  /// `--fushi-popup-zoom` 缩放内容字号、`--dict-columns` 决定词典多列布局。与 in-app 弹窗
  /// 注入的 md 变量 / --dict-columns / zoom 同源（dictionary_popup_webview / popup_settings_injection 一致）。
  ///
  /// [colorScheme] 是扩展「主题：跟随 / 浅色 / 深色」设置随查词请求体带来的显式明暗
  /// （`'dark'` / `'light'`，已由 `remoteLookupColorSchemeOf` 校验）；null = 跟随 app
  /// 当前明暗。用户覆盖色（[PopupAppearanceInputs.overrideDictionaryColor]）不随它变，与 in-app 弹窗同律。
  ///
  /// `--fushi-popup-settings` = 弹窗里能不能打开「弹窗设置」面板。只在这份（当前生效的配置）里给：
  /// 扩展选了别的配置时，面板改的不是它正在用的那一份。
  Map<String, String> browserExtensionThemeColors(String? colorScheme) =>
      <String, String>{
        ..._themeColorsFrom(
          colorScheme,
          _context.popupDictionary.activePopupAppearance(),
        ),
        if (lookupPopupSettingsHandler != null) '--fushi-popup-settings': '1',
      };

  /// 反馈 biLEesNqWb：[browserExtensionThemeColors] 按浏览器扩展所选的**非激活**配置算
  /// ——主题、弹窗列数 / 字号 / 尺寸 / 滚动 / 滑动关闭 / 音调去重都取 [view]；墨水屏是设备
  /// 设置（不随配置走），视图里就是 live 值。
  Map<String, String> browserExtensionThemeColorsForView(
    ProfileSettingsView view,
    String? colorScheme,
  ) => _themeColorsFrom(
    colorScheme,
    _context.popupDictionary.popupAppearanceForView(view),
  );

  Map<String, String> _themeColorsFrom(
    String? colorScheme,
    PopupAppearanceInputs inputs,
  ) {
    // 显式 'dark' / 'light' 优先；其它（null）跟随 app 当前明暗。
    final bool dark =
        colorScheme == 'dark' ||
        (colorScheme != 'light' && inputs.theme.isDarkMode);
    final ColorScheme s = inputs.theme.buildColorScheme(
      dark ? Brightness.dark : Brightness.light,
    );
    // 卡面底色跟随主题 scheme.surface（popupCardSurface 单一真源），
    // override 优先级不变。
    final Color bgColor = popupCardSurface(
      scheme: s,
      override: inputs.overrideDictionaryColor,
    );
    // BUG-736：核心色/圆角/列数变量的取值统一来自 buildPopupThemeCssVars——与 in-app
    // 弹窗注入器（popup_settings_injection / dictionary_popup_webview）同一真源，
    // 根除「扩展漏抄一处、退化成灰高亮/白字/直角」的手抄漂移。
    // 注：--md-surface-container-high 沿用扩展侧历史行为，override 色一并顶掉它。
    final Map<String, String> vars = buildPopupThemeCssVars(
      scheme: s,
      backgroundColor: bgColor,
      surfaceContainerHigh:
          inputs.overrideDictionaryColor ?? s.surfaceContainerHigh,
      dictionaryColumns: inputs.dictionaryColumns,
    );
    // BUG-688：浏览器浮动弹窗只跟「词典字号」，**不叠加** app 的「界面大小」(appUiScale)。
    // 叠加 appUiScale 会把弹窗放大到 1.5×+ → 浮在网页上盖住大半屏、需滚动条，且大 zoom 作用于
    // 嵌套容器时触发 Blink「CSS zoom + 振假名(rt)绝对定位错位」→ 假名与正文重叠（app 内缩放的
    // 是页面根 documentElement，无此问题；扩展只能缩放浮层嵌套容器）。要更大在词典字号设置里调。
    // 与无头服务端同一函数（fushi_engine extension_popup_appearance.dart）。
    final double zoom = extensionPopupZoom(inputs.dictionaryFontSize);
    return <String, String>{
      // BUG-688：content.css/popup.css 的正文色/底色直接读 --text-color / --background-color
      // （见 content.css `color: var(--text-color)` / `background-color: var(--background-color)`）。
      // 与 in-app _themeVariablesJs 一致地下发这两个核心变量；漏了它们会导致弹窗容器色回落到
      // data-theme 块的 #000/#fff 或宿主页继承（主题分裂：米卡 + 黑底 + 灰字）。
      '--text-color': vars['--text-color']!,
      '--background-color': vars['--background-color']!,
      // BUG-736：查到词的高亮色。漏发时 popup.css 回落到灰 rgba(160,160,160,0.4)，与 app
      // 内的主题主色高亮不一致（这是「扩展弹窗和 app 不一样」最扎眼的一处）。
      '--fushi-primary-highlight': vars['--fushi-primary-highlight']!,
      // BUG-736：卡片底色 alpha 合成用的 RGB 三元组（配 popup.css 的 --fushi-card-bg-alpha）。
      // 漏发时回落到纯白 255,255,255。
      '--fushi-card-bg-rgb': vars['--fushi-card-bg-rgb']!,
      // BUG-688：实际采用的明暗（扩展显式要求的，否则 app 当前的），content.js 据此把
      // #entries-container 的 data-theme 对齐本 map 的 --md-*（而非宿主网页
      // prefers-color-scheme），根除「data-theme 跟宿主页 / --md-* 跟 app」的分裂。
      '--fushi-color-scheme': dark ? 'dark' : 'light',
      '--md-surface-container-high': vars['--md-surface-container-high']!,
      '--md-surface-container': vars['--md-surface-container']!,
      '--md-on-surface': vars['--md-on-surface']!,
      '--md-on-surface-variant': vars['--md-on-surface-variant']!,
      '--md-outline-variant': vars['--md-outline-variant']!,
      '--md-primary': vars['--md-primary']!,
      // BUG-736：主色上的文字/图标色（popup.css `color: var(--md-on-primary,#fff)`）。
      '--md-on-primary': vars['--md-on-primary']!,
      // M3E 视觉层 / m3e-tokens.css 的色角色（与 in-app 注入同源，扩展对齐同一套令牌）。
      '--md-primary-container': vars['--md-primary-container']!,
      '--md-on-primary-container': vars['--md-on-primary-container']!,
      '--md-secondary-container': vars['--md-secondary-container']!,
      '--md-on-secondary-container': vars['--md-on-secondary-container']!,
      '--md-tertiary': vars['--md-tertiary']!,
      '--md-on-tertiary': vars['--md-on-tertiary']!,
      '--md-tertiary-container': vars['--md-tertiary-container']!,
      '--md-on-tertiary-container': vars['--md-on-tertiary-container']!,
      '--md-surface-container-low': vars['--md-surface-container-low']!,
      '--md-surface-container-highest': vars['--md-surface-container-highest']!,
      '--md-outline': vars['--md-outline']!,
      '--md-inverse-surface': vars['--md-inverse-surface']!,
      '--md-inverse-on-surface': vars['--md-inverse-on-surface']!,
      '--md-error': vars['--md-error']!,
      // 扩展「跟随 Fushi」镜像完整 ColorScheme（表面阶梯 / 反色 / 错误容器）以及生成它的种子、
      // 变体、纯黑开关：扩展页面与 app 逐色一致，另一明暗按同一算法派生（theme-palette.js）。
      // 只给扩展：in-app 弹窗不读这些键。
      '--md-surface': cssRgb(s.surface),
      '--md-surface-container-lowest': cssRgb(s.surfaceContainerLowest),
      '--md-inverse-primary': cssRgb(s.inversePrimary),
      '--md-secondary': cssRgb(s.secondary),
      '--md-on-secondary': cssRgb(s.onSecondary),
      '--md-on-error': cssRgb(s.onError),
      '--md-error-container': cssRgb(s.errorContainer),
      '--md-on-error-container': cssRgb(s.onErrorContainer),
      if (inputs.theme.activeSeedColor != null)
        '--fushi-theme-seed': cssRgb(inputs.theme.activeSeedColor!),
      '--fushi-theme-variant': inputs.theme.activeSchemeVariant.name,
      // 系统取色：方案直接由强调色 fromSeed 生成，不走自定义 / 预设的无彩度中性派生。
      '--fushi-theme-system': inputs.theme.appThemeKey == 'system-theme'
          ? '1'
          : '0',
      // Android 完整壁纸调色板不能从单一主色派生另一明暗；只按同源 identity
      // 复用已下发的准确镜像，换壁纸后淘汰另一明暗的旧缓存（HBK-AUDIT-030）。
      if (inputs.theme.activeSystemPaletteIdentity != null)
        '--fushi-theme-palette-id': inputs.theme.activeSystemPaletteIdentity!,
      '--fushi-theme-neutral': inputs.theme.activeCustomThemeNeutralDerived
          ? '1'
          : '0',
      '--fushi-pure-black': inputs.theme.pureBlackDark ? '1' : '0',
      // BUG-736：卡片圆角。漏发时 popup.css 回落到硬编码 10px，与 app 内用户设定的圆角
      // （FushiRadii.cardValue，经 buildPopupThemeCssVars）不一致。与两个 in-app 注入器同源。
      '--fushi-radius-card': vars['--fushi-radius-card']!,
      // 弹窗尺寸精细化：扩展弹窗默认跟随 app 内 popupMaxWidth/Height，用户显式
      // 解锁「浏览器扩展独立尺寸」后改用扩展自己的键（extensionPopupEffectiveSize）。
      '--fushi-popup-max-width': '${inputs.popupSize.width.round()}px',
      '--fushi-popup-max-height': '${inputs.popupSize.height.round()}px',
      '--fushi-popup-zoom': zoom.toStringAsFixed(4),
      '--dict-columns': '${inputs.dictionaryColumns}',
      // 「滑动关闭查词弹窗」偏好（enableSwipeToClose）下发给扩展 content.js：非 CSS 变量、
      // 仅 JS 消费（content.js 据此决定是否给浮动弹窗启用水平拖关手势）。走 theme 传输通道
      // 与 --fushi-color-scheme 同法（那个也被当 data-theme 而非 CSS 值消费）。值 '1'/'0'。
      '--fushi-swipe-close': inputs.swipeToClose ? '1' : '0',
      // 「查词音量」（0..1，非 CSS 变量）：扩展 word-audio-volume.js 按它放单词发音（反馈 X28C4x4Enr）。
      '--fushi-lookup-audio-volume': inputs.lookupAudioVolumeGain
          .toStringAsFixed(2),
      // BUG-1026：查词弹窗滚轮速度倍率下发给扩展 content.js（非 CSS 变量、仅 JS 消费）。
      // content.js fushiRender 读它设 window.__fushiPopupWheelSpeed（与 in-app 注入同名
      // 全局），popup.js 的 wheel factor 乘它。走 theme 通道与 --fushi-swipe-close 同法。
      '--fushi-wheel-speed': inputs.wheelSpeed.toStringAsFixed(3),
      // BUG-2284：墨水屏「瞬时滚动」下发给扩展 content.js（非 CSS 变量、仅 JS 消费）。
      // content.js fushiRender 读它设 window.__fushiPopupInstantScroll（与 in-app 注入
      // 同名全局），popup.js 的 wheel 监听据此改走固定步长瞬跳。值 '1'/'0'。
      '--fushi-instant-scroll': inputs.instantScroll ? '1' : '0',
      // 瞬时滚动的滚轮步长（占视口比例）同通道下发；content.js 设
      // window.__fushiPopupInstantScrollWheelStep。触摸半边扩展侧不挂监听，不下发。
      '--fushi-instant-scroll-wheel-step': inputs.instantScrollWheelStep
          .toStringAsFixed(3),
      // BUG-4935：与 in-app 注入共用显示设置快照，解码表由同一描述生成。
      ...inputs.displayPrefs.themeVars,
      // 浏览器扩展的唯一材质是液态玻璃（不再跟随 app 设计系统，用户 2026-10-04 拍板）；
      // 这条只剩墨水屏开关：墨水屏下发 '0'，content.js 让浮动弹窗保持不透明（非 CSS 变量、
      // 仅 content.js 消费）。
      '--fushi-glass': inputs.einkMode ? '0' : '1',
    };
  }

  /// 弹窗尺寸精细化 Phase D：浏览器扩展弹窗被拖右下角把手调整尺寸后，content.js 经
  /// 扩展 ↔ app bridge（POST `/api/extension/popup-size`）回写最终基准最大宽高，由
  /// [FushiApiServer] 的 `onExtensionPopupSize` sink 调到这里。先 clamp 到与设置页两滑杆
  /// 同一 250-2000/200-1600（[resolveExtensionPopupSize]，任何异常/越界客户端都写不穿），
  /// 再按「拖即解锁」好品味写真值：一动手定制扩展尺寸就脱钩「跟随 app 内」——置
  /// [setExtensionPopupIndependentSize]`(true)` + 写 extension 宽/高键。滑杆与拖拽写同一真
  /// 值，下次查词 `PopupDictionaryEntry.extensionPopupEffectiveSize` 以新值下发（预期行为）。**只写扩展键**，
  /// 绝不碰 overlay / popupMax（app 内 / app 外覆盖窗各自的真值，串台即破坏它们）。
  void _applyExtensionPopupSize(double maxWidth, double maxHeight) {
    final LookupSize size = resolveExtensionPopupSize(
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );
    unawaited(_prefs.setExtensionPopupIndependentSize(true));
    _prefs.setExtensionPopupMaxWidth(size.width);
    _prefs.setExtensionPopupMaxHeight(size.height);
  }

  /// 扩展弹窗里的「弹窗设置」面板：读写走设置页同一份（`lookup_popup_settings_port.dart`），回包带上
  /// 写入之后的主题变量。面板在主窗口就绪前读写不了（设置行要界面上下文），回 null。
  Future<Map<String, Object?>?> _extensionPopupSettings(
    Map<String, Object?> request,
  ) async {
    final Map<String, Object?>? reply = await lookupPopupSettingsHandler?.call(
      request,
      LookupPopupSettingsSurface.extension,
    );
    if (reply == null) return null;
    return <String, Object?>{
      ...reply,
      'headerButtons': _prefs.popupHeaderButtons.toExtensionJson(),
      'theme': browserExtensionThemeColors(remoteLookupColorSchemeOf(request)),
    };
  }

  /// 端口 / 密钥 / 访问范围变更后的统一收尾：服务开着就按新配置重启，并把新的
  /// host/port/token 写进本机已解压的浏览器扩展副本（扩展靠它自动配置；此前只在
  /// 扩展内容指纹变化时才重写，改密钥后扩展永远拿着旧 token → 「API 密钥不匹配」）。
  ///
  /// 端口被占时抛 [SyncServerPortInUseException]（此时开关已被复位为 false）。
  Future<void> applyFushiApiServerConfigChange() async {
    try {
      if (_prefs.fushiApiServerEnabled) {
        await stopFushiApiServer();
        await startFushiApiServer();
      }
    } finally {
      await syncBrowserExtensionServerConfig();
    }
  }

  /// 改端口：新端口被占时**回滚到旧端口**并在旧端口上重新拉起服务，返回 false；
  /// 成功返回 true。服务关着时只落偏好。
  Future<bool> changeFushiApiPort(int port) async {
    final int previous = _prefs.fushiApiPort;
    if (port == previous) return true;
    final bool wasEnabled = _prefs.fushiApiServerEnabled;
    await _prefs.setFushiApiPort(port);
    try {
      await applyFushiApiServerConfigChange();
      return true;
    } on SyncServerPortInUseException {
      await _prefs.setFushiApiPort(previous);
      if (wasEnabled) await _prefs.setFushiApiServerEnabled(true);
      try {
        await applyFushiApiServerConfigChange();
      } on SyncServerPortInUseException catch (e) {
        // 旧端口在这期间也被别的进程占了：start 已把开关复位为 false，服务如实
        // 停着；端口仍回滚到旧值，结果同样是「没改成」。
        debugPrint('Fushi API rollback to port $previous failed: $e');
      }
      return false;
    }
  }

  /// 把当前 server 真值写进本机已解压的浏览器扩展副本（没装过不落盘）。
  Future<void> syncBrowserExtensionServerConfig() async {
    if (!browserExtensionInstallAvailableOn(defaultTargetPlatform)) return;
    if (!_context.moduleVisibility.isEnabled(ModuleId.web)) return;
    await _queueExtensionCopyWrite(
      () =>
          rewriteBrowserExtensionServerConfig(_currentExtensionServerConfig()),
    );
  }

  /// [fushiApiKey] 为空时播种一枚随机 key（与 sync server 同款密码学安全随机源），
  /// 返回是否真的播种了。**绝不覆盖**非空值：主 Fushi API 一旦有 key，本机回环请求
  /// 也必须带 key，覆盖会让已配好的客户端（Yomitan / 浏览器扩展 / 另一台设备）401。
  Future<bool> seedFushiApiKeyIfEmpty() async {
    if (_prefs.fushiApiKey.isNotEmpty) return false;
    await _prefs.setFushiApiKey(FushiSyncServer.generateToken());
    return true;
  }

  /// 用户在设置里拨动「Fushi API 服务器」开关。与 [setFushiApiServerEnabled] 的区别：
  /// **从关到开**那一刻若 key 为空就先播种一枚（复习模块的 AnkiConnect 兼容端点没
  /// key 时只收回环请求，别的设备连它必须带 key）。已开着 + 空 key 的存量用户不走
  /// 这里（启动只读偏好），他们不带 key 的本机客户端不会突然 401。
  Future<void> setFushiApiServerEnabledByUser(bool value) async {
    if (value && !_prefs.fushiApiServerEnabled) {
      await seedFushiApiKeyIfEmpty();
    }
    await _prefs.setFushiApiServerEnabled(value);
  }

  // ── 浏览器扩展「试一试」页 ───────────────────────────────────────────
  /// 新手引导装完扩展后给用户验的那张页面的地址。必须是 http（`file://` 在 Chrome 下
  /// 默认不给扩展权限，证明不了任何事），由本机 yomitan-api server 提供，所以 app 在跑
  /// 就一定打得开。
  String get browserExtensionTestPageUrl =>
      'http://127.0.0.1:${_prefs.fushiApiPort}$kBrowserExtensionTestPagePath';

  /// 试用页 HTML：请求到达时才生成——例句按用户**已装词典**的词头语言挑（与引导内查词
  /// 教程同一真相源 [onboardingSampleLanguage]），文案随当前 app 语言。
  String buildBrowserExtensionTestPageHtml() {
    final String language = onboardingSampleLanguage(
      dictionarySourceLanguages: _context.dictRepo.dictionaries.map(
        (Dictionary dictionary) => dictionary.effectiveSourceLanguage,
      ),
    );
    return buildBrowserExtensionTestPage(
      sentence: kOnboardingSampleSentences[language]!,
      languageTag: language,
      strings: BrowserExtensionTestPageStrings(
        title: t.browser_extension_test_page_title,
        intro: t.browser_extension_test_page_intro,
        probeChecking: t.browser_extension_test_page_probe_checking,
        probeOk: t.browser_extension_test_page_probe_ok,
        probeMissing: t.browser_extension_test_page_probe_missing,
        stepPopupTitle: t.browser_extension_test_page_step_popup_title,
        stepPopupBody: t.browser_extension_test_page_step_popup_body,
        stepLookupTitle: t.browser_extension_test_page_step_lookup_title,
        stepLookupBody: t.browser_extension_test_page_step_lookup_body,
        sampleLabel: t.browser_extension_test_page_sample_label,
      ),
    );
  }

  // ── yomitan-api server (lifecycle) ──────────────────────────────────
  FushiApiServerManager? _yomitanServerManager;

  /// 启动时自启 Fushi API 服务器（yomitan-api server）撞上的端口；没冲突为 null。
  /// 自启在 `runApp` 之前、且 fire-and-forget，失败时还没有 UI——冲突留在这里，
  /// 由 `installFushiApiPortConflictNotice` 等 Navigator 就绪后弹窗并清回 null。
  final ValueNotifier<int?> fushiApiStartupPortConflict = ValueNotifier<int?>(
    null,
  );

  /// 浏览器扩展网页视频沉浸时间 → 学习统计的桥（POST `/api/extension/study` 的
  /// sink）。与 server manager 同寿命：懒建于 [_ensureYomitanManager]，
  /// [stopFushiApiServer] / 每一代关库前（[addDatabaseCloseQuiescer]）封段等落库。
  BrowserVideoStudyBridge? _browserVideoStudyBridge;

  BrowserVideoStudyBridge _ensureBrowserVideoStudyBridge() {
    final BrowserVideoStudyBridge? existing = _browserVideoStudyBridge;
    if (existing != null) return existing;
    final BrowserVideoStudyBridge bridge = BrowserVideoStudyBridge(
      database: () => _context.database,
      statCalendar: () => _prefs.statCalendar,
      // 暂停且在场时的空闲门：与阅读面 / app 内视频同一设置。
      studyIdleTimeout: () => _prefs.readingIdleTimeout,
    );
    // 桥本身跟 server manager 同寿命（进程级），但它持 StudyClock 写链：每一代关库前
    // 封段并等写完，否则最后一段丢、或 stop 落在已关闭连接上。幂等，可与
    // stopFushiApiServer 重复调。
    _context.addDatabaseCloseQuiescer(bridge.stopAll);
    return _browserVideoStudyBridge = bridge;
  }

  /// 复习模块（SRS）的 AnkiConnect v6 兼容端点：模块开着时由 `srs_app_runtime.dart`
  /// 注入，关着时为 null（Fushi API 根路径 404，不暴露）。运行中切换立即作用到在跑的
  /// server，下次启动也带上。
  SrsAnkiConnectEndpoint? _srsAnkiConnectEndpoint;

  SrsAnkiConnectEndpoint? get srsAnkiConnectEndpoint => _srsAnkiConnectEndpoint;

  set srsAnkiConnectEndpoint(SrsAnkiConnectEndpoint? endpoint) {
    _srsAnkiConnectEndpoint = endpoint;
    _yomitanServerManager?.ankiConnectEndpoint = endpoint;
  }

  FushiExtensionApiCore? _extensionApiCore;

  /// 浏览器扩展端点（YouTube 字幕 / 外挂字幕解析 / 在线字幕搜索下载 / 字体列表 /
  /// 弹窗尺寸回写 / 视频沉浸时间）与 HTTP 无关的核心，懒建。Fushi API server 与
  /// app 内浏览器共用这一个实例（在线字幕候选缓存挂在实例上，search→fetch 必须同一个）；
  /// HTTP 服务没开时 app 内浏览器也直接 `extensionApiCore.handle(path, body)`。
  FushiExtensionApiCore get extensionApiCore =>
      _extensionApiCore ??= FushiExtensionApiCore(
        // 「查字幕」：复用用户在 app 设置里配好的全部在线字幕来源，与视频页「找字幕」同一批。
        subtitleRegistryProvider:
            _context.downloadCenter.subtitleSearchRegistry,
        // 字体真源是 app 字体目录（与「自定义字体」页同一份）。
        fontApi: _context.browserExtensionFontApi,
        onExtensionPopupSize: _applyExtensionPopupSize,
        onExtensionPopupSettings: _extensionPopupSettings,
        onExtensionStudy: _ensureBrowserVideoStudyBridge().onSample,
        // 反馈 KGC1ifR1a3：扩展 / app 内浏览器看网页视频时收藏当前句 / 视频本身，写 App
        // 收藏夹同一份收藏句（FavoriteSentenceRepository，来源 web）。
        onVideoFavorite: (ExtensionVideoFavoriteRequest request) =>
            handleExtensionVideoFavorite(
              repository: FavoriteSentenceRepository(_context.database),
              request: request,
            ),
        // canvas 渲染的网页阅读器（BookWalker 等）抓图取词：与漫画 / 视频暂停帧同一套 OCR。
        imageOcr: (Uint8List image) =>
            _ensureExtensionImageOcr().recognize(image),
      );

  /// 浏览器扩展 / app 内浏览器抓图取词的识别会话（懒建，设置变了自动换会话；
  /// [dispose] 时关掉，释放模型 isolate 与临时目录）。
  late final OwnedSlot<ExtensionImageOcrService> _extensionImageOcrSlot =
      OwnedSlot<ExtensionImageOcrService>(
        'extensionImageOcr',
        (ExtensionImageOcrService service) => service.close(),
      );

  ExtensionImageOcrService _ensureExtensionImageOcr() =>
      _extensionImageOcrSlot.obtain(
        _context.processLifetime,
        () => ExtensionImageOcrService(
          prepare: _context.prepareExtensionImageOcr,
          configKey: () =>
              '${_prefs.mangaOcrEnginePreference}|${_prefs.mangaOcrLocalModel}|'
              '${_prefs.mangaOcrLensLanguage}|${_prefs.mangaOcrIgnoreFurigana}',
        ),
      );

  FushiApiServerManager _ensureYomitanManager() {
    final FushiApiServerManager? existing = _yomitanServerManager;
    if (existing != null) return existing;
    return _yomitanServerManager = FushiApiServerManager(
      lookupService: _context.syncHost.createRemoteLookupService(),
      // BUG-530：注入挖词/历史，让浏览器扩展在 yomitan-api server 上查词+制卡真正可用
      // （扩展被安装助手自动配置指向本 server 的 port/token）。
      miningService: _context.syncHost.createRemoteMiningService(),
      historyService: _context.syncHost.createRemoteHistoryService(),
      // BUG-530：主题色随查词响应下发，扩展弹窗实时跟随用户主题色（改主题即生效）。
      themeColorsProvider: browserExtensionThemeColors,
      // 单词音频（1139②）：能播的来源（已启用音频源 + 选过的 TTS 兜底声音，BUG-5944）
      // 随查词响应下发，扩展弹窗据此渲染 ♪ 按钮（点击 → /api/lookup/audio 解析 →
      // HTML5 Audio 播放）。
      audioSourcesProvider: () => lookupWordAudioEntries(
        enabledSources: _context.enabledAudioSources,
        prefs: _prefs,
        lookupLanguage: _context.effectiveLookupLanguage(),
      ),
      // 查词后自动朗读：与 app 内弹窗/app 外浮窗/剪贴板面板同一个全局偏好（读同一个
      // ReaderFushiSource 真相源），扩展弹窗渲染后自动播首条词发音，不再只能手动点 ♪。
      autoReadOnLookupProvider: () => _context.autoReadOnLookup,
      // 「统一词典样式」：与 app 内弹窗 / 桌面查词窗同一个偏好（popup_settings_injection
      // 注入的 window.__fushiDictUnifiedStyle），扩展弹窗据此决定是否统一词典配色。
      dictionaryUnifiedStyleProvider: () => _prefs.dictionaryUnifiedStyle,
      // BUG-726：内置扩展内容指纹随查词响应下发（`extensionBuild`），扩展 background
      // 与自身 FUSHI_DEFAULTS.build 比对，不一致即 chrome.runtime.reload() 从磁盘拉新。
      // 只报磁盘副本已就位的那一版；启动刷新结束前返回 null（字段省略），扩展不动。
      extensionBuildProvider: () => browserExtensionPublishedBuild,
      // app 当前 UI 语言（Slang languageTag：'en' / 'zh-CN' / 'ja' / 'pt-BR' …）随
      // status 探活的 `locale` 与查词响应的 `appLocale` 下发，扩展弹窗 / 面板文案跟随
      // app 语言；扩展收不到时回落浏览器语言。
      appLocaleProvider: () => LocaleSettings.currentLocale.languageTag,
      // BUG-1718：词典自带 CSS + 用户自定义 CSS 随查词响应按 revision 门控下发，
      // 扩展弹窗才能和 app 内弹窗渲染出同一套词典样式（mdx 词典尤其依赖它）。
      popupDictionaryCssProvider: browserExtensionPopupDictionaryCss,
      // 词典图片（外字 / 音调 SVG）：扩展弹窗的 <img> 从这里取，与互联 host 同一个引擎命令。
      dictionaryMediaProvider: FushiDicts.mediaFile,
      // 弹窗尺寸精细化 Phase D：扩展弹窗被拖角调整尺寸后经 bridge 回写的 sink——clamp + 拖即
      // 解锁 + 只写扩展键（下次查词 browserExtensionThemeColors 读新 extensionPopupEffectiveSize
      // 即以新尺寸下发，闭环）。
      onExtensionPopupSize: _applyExtensionPopupSize,
      onExtensionPopupSettings: _extensionPopupSettings,
      // 扩展网页视频沉浸时间：每条播放样本喂给桥 → 每个 mediaKey 一个
      // VideoWatchTracker + StudyClock（只计首次覆盖，与视频页同口径）。
      onExtensionStudy: _ensureBrowserVideoStudyBridge().onSample,
      // 反馈 PtsjrnVmH9：扩展在统计中的网页视频页上查词 / 制卡，记到该视频名下
      // （查词 / 制卡计数与 app 内视频页同一张表、同一来源 video）。
      onExtensionStudyActivity: _ensureBrowserVideoStudyBridge().onActivity,
      // BUG-3141：扩展查词弹窗 ☆/★ 收藏。浏览器同属「app 外查词表面」，与 app 外浮窗 /
      // 剪贴板面板的 favoriteEntry / favoriteCheck 走同一份读写（跨源判 / 跨源删 / 单源写）。
      onExtensionFavorite: _browserExtensionFavorite,
      // 浏览器扩展连接探活：扩展任一端点命中即刷新 last-seen 时间戳，供扩展管理页
      // 的「验证插件已正常启用」连接检测显示（扩展 SW 启动时主动打 /api/extension/status，
      // 故装完扩展即刷新，无需用户先划词）。
      onExtensionSeen: () => _browserExtensionLastSeenAt = DateTime.now(),
      // BUG-1079：扩展经 /api/extension/status 请求体自报「浏览器中实际加载的 build」。
      // 记到 ValueNotifier 供扩展管理页与内置指纹比对：不一致 = 扩展自更新未生效
      // （用户从别的目录加载 / reload 失败），页面显示更新警示条。
      onExtensionReport: (String build, String? version, bool? packed) {
        _browserExtensionReportedAt = DateTime.now();
        browserExtensionReportedPacked.value = packed;
        browserExtensionReportedBuild.value = build;
      },
      // 「查字幕」扩展桥：Side Panel 搜索/下载字幕经 /api/subtitle/{search,fetch}
      // 复用**用户在 app 设置里配好的全部在线字幕来源**（Jimaku / OpenSubtitles /
      // AJATT），与视频页的「找字幕」同一批 provider；一个都没配时端点回 no-provider。
      subtitleRegistryProvider: _context.downloadCenter.subtitleSearchRegistry,
      // 新手引导「试一试」页：GET /onboarding/extension-test 到达时才生成 HTML。
      extensionTestPageProvider: buildBrowserExtensionTestPageHtml,
      // 扩展字幕外观「字体」下拉框：字体真源是 app 字体目录（与「自定义字体」页
      // 同一份 font_catalog 偏好 + custom_fonts 目录），推荐字体下载也走页面同一套
      // FontDownloadService，扩展装的字体在 app 里立刻可用。
      fontApi: _context.browserExtensionFontApi,
      // 复习（SRS）扩展端点：模块开着时 SrsAppHost.current 非 null；关着时 404。
      srsApiProvider: () => _context.currentSrsExtensionApi,
      // 反馈 biLEesNqWb：扩展手动选配置 + 「浏览器」媒体类型绑定——按解析出的配置的只读
      // 设置视图处理扩展请求，不切换 App 的激活配置。
      profileApi: browserExtensionProfileApi,
      // 上面四个扩展端点依赖的同一份核心：server 与 app 内浏览器共用一个实例。
      extensionApiCore: extensionApiCore,
      tokenizer: JapaneseLanguage.instance.textsToWordsWithReadings,
    )..ankiConnectEndpoint = _srsAnkiConnectEndpoint;
  }

  /// BUG-3141：浏览器扩展查词弹窗收藏的 app 侧实现（`/api/extension/favorite`）。
  Future<bool> _browserExtensionFavorite(ExtensionFavoriteRequest request) =>
      overlayToggleOrCheckFavoriteWord(
        db: _context.database,
        toggle: request.toggle,
        expression: request.expression,
        reading: request.reading,
        addSourceType: overlayStatSourceType(),
        dateKey: _prefs.statCalendar.dateKeyOf(DateTime.now()),
        glossary: request.glossary,
        sentence: request.sentence,
      );

  /// 反馈 biLEesNqWb：浏览器扩展选配置的 app 侧实现（列配置 + 解析扩展请求按哪份配置
  /// 处理：扩展所选 > 「浏览器」媒体类型绑定 > 跟随 App，都不切换 App）。由 main.dart 在
  /// initialise() 之前注入（server 在 initialise 内启动）；未注入时扩展的配置列表端点
  /// 404、请求头被忽略，所有扩展请求按 App 当前生效的设置处理。
  ExtensionProfileApi? browserExtensionProfileApi;

  // BUG-726：内置扩展指纹缓存（refreshBrowserExtensionCopy 启动时填充）。
  String? _browserExtensionBuild;

  /// BUG-726：当前 app 内置浏览器扩展的内容指纹（build）。扩展管理页显示版本、
  /// 判断磁盘副本是否最新。启动时由 [refreshBrowserExtensionCopy] 异步算好，算好前为 null。
  String? get browserExtensionBuild => _browserExtensionBuild;

  /// 下发给扩展的指纹（`extensionBuild`）：磁盘副本上真实就位的那一版，扩展据此从磁盘
  /// 重载。每次动过磁盘副本后由 [_updateExtensionCopies] 按磁盘现状重取；启动刷新结束前
  /// 为 null。与 [browserExtensionBuild]（app 内置的版本，给界面看）不是一回事：刷新失败时
  /// 两者不同（BUG-6330）。
  String? get browserExtensionPublishedBuild => _browserExtensionPublishedBuild;
  String? _browserExtensionPublishedBuild;

  /// 磁盘副本的写者排队：启动刷新、「准备扩展」、改密钥后的重写会同时发生，交错着写会
  /// 互相覆盖文件、或者把旧密钥写回去。
  Future<void> _extensionCopyQueue = Future<void>.value();

  Future<T> _queueExtensionCopyWrite<T>(Future<T> Function() write) async {
    final Future<void> previous = _extensionCopyQueue;
    final Completer<void> done = Completer<void>();
    _extensionCopyQueue = done.future;
    try {
      await previous;
      return await write();
    } finally {
      done.complete();
    }
  }

  /// 更新磁盘副本，**之后**才按磁盘现状公布指纹；更新失败也重取一次（旧副本仍在，
  /// 报它真实的版本），错误照常抛出。
  Future<T> _updateExtensionCopies<T>(Future<T> Function() update) =>
      _queueExtensionCopyWrite(() async {
        try {
          return await update();
        } finally {
          _browserExtensionPublishedBuild =
              await publishableBrowserExtensionBuild();
        }
      });

  BrowserExtensionServerConfig _currentExtensionServerConfig() =>
      BrowserExtensionServerConfig(
        host: '127.0.0.1',
        port: _prefs.fushiApiPort,
        token: _prefs.fushiApiKey,
      );

  /// 安装助手「准备扩展」：把内置扩展解压到磁盘（[prepareBundledBrowserExtension]），
  /// 返回目录绝对路径。
  Future<String> prepareBrowserExtensionCopy({
    required BrowserExtensionServerConfig serverConfig,
  }) => _updateExtensionCopies(
    () => prepareBundledBrowserExtension(serverConfig: serverConfig),
  );

  // 浏览器扩展连接探活：last-seen 时间戳。yomitan-api server 收到任一扩展端点请求即
  // 刷新（见 [_ensureYomitanManager] 的 onExtensionSeen）。扩展管理页据此判断「插件是否
  // 已正常启用并连上本机」。null = 从未收到过扩展请求。
  DateTime? _browserExtensionLastSeenAt;

  /// 浏览器扩展最近一次访问本机 yomitan-api server 的时间（null = 从未连上）。
  /// 扩展管理页「验证插件已正常启用」据此判断连接状态。
  DateTime? get browserExtensionLastSeenAt => _browserExtensionLastSeenAt;

  /// BUG-1079：扩展自报的「浏览器中实际加载的 build」（/api/extension/status 请求体）。
  /// null = 从未上报（旧扩展发 '{}' / 从未连接）。扩展管理页用 ValueListenableBuilder
  /// 订阅，与 [browserExtensionBuild] 比对：不一致即显示「扩展需手动重新加载」警示。
  final ValueNotifier<String?> browserExtensionReportedBuild =
      ValueNotifier<String?>(null);

  /// 扩展自报的安装方式：true = 从 .crx 安装（更新要重新安装），false = 加载已解压，
  /// null = 未上报 / 浏览器没给出。
  final ValueNotifier<bool?> browserExtensionReportedPacked =
      ValueNotifier<bool?>(null);

  // BUG-1079：最近一次扩展自报版本的时间戳（内存态，与 last-seen 同生命周期）。
  DateTime? _browserExtensionReportedAt;

  /// BUG-1079：扩展最近一次自报版本的时间（null = 从未上报）。
  DateTime? get browserExtensionReportedAt => _browserExtensionReportedAt;

  /// BUG-726：把已解压的浏览器扩展副本刷新到当前 app 内置版本（详见
  /// [refreshBundledBrowserExtensionIfStale]），刷新结束后才公布指纹供查词响应下发。
  /// 只在有扩展安装引导的平台跑（[browserExtensionInstallAvailableOn]）；iOS no-op。
  Future<void> refreshBrowserExtensionCopy() async {
    if (!browserExtensionInstallAvailableOn(defaultTargetPlatform)) return;
    _browserExtensionBuild = await bundledBrowserExtensionFingerprint();
    await _updateExtensionCopies(
      () => refreshBundledBrowserExtensionIfStale(
        serverConfig: _currentExtensionServerConfig(),
      ),
    );
  }

  Future<void> startFushiApiServer() async {
    try {
      await _ensureYomitanManager().start(
        port: _prefs.fushiApiPort,
        apiKey: _prefs.fushiApiKey,
        accessPolicy: _prefs.fushiApiAccessPolicy,
      );
      // 用户在提醒弹出前已从别处把服务器开起来：过时的冲突不再弹。
      fushiApiStartupPortConflict.value = null;
    } on SyncServerPortInUseException {
      await _prefs.setFushiApiServerEnabled(false);
      rethrow;
    }
  }

  Future<void> stopFushiApiServer() async {
    await _yomitanServerManager?.stop();
    // server 停了就不会再来样本：把扩展视频正在统计的段封掉、等最后一笔落库。
    await _browserVideoStudyBridge?.stopAll();
  }

  /// TODO-1266：浏览器扩展「安装助手」调用——「装完即用」。确保 yomitan-api server 就绪，
  /// 让扩展装完即可连上本机 app，不必用户再手动去设置里开 server（省掉装完 401 连不上）。
  ///
  /// 幂等 + 不覆盖既有真值（安全 + 向后兼容）：
  /// - token：仅当 [fushiApiKey] 为空时才生成一枚随机 token 并落盘；**绝不覆盖**用户手填
  ///   或此前已配对的非空 token（覆盖会踢掉扩展已保存的 token 造成 401）。播种在启动/注入前
  ///   完成，保证 server 实际使用的 token 与随后注入扩展 `fushi-defaults.js` 的 token 一致。
  /// - server：仅当当前未启用时才置位并启动；已启用则**跳过不重启**（不打断在跑的 server、
  ///   不干扰活动连接）。[startFushiApiServer] 本身也幂等（管理器 `if (_server != null)`）。
  ///
  /// 返回 true 表示 server 现在已启用（且预期在运行）；false 表示因端口占用启动失败
  /// （此时 [startFushiApiServer] 已把 [fushiApiServerEnabled] 复位为 false，
  /// 调用方据此提示用户端口冲突）。
  Future<bool> ensureFushiApiServerForBrowserExtension() async {
    // token 就绪：空才播种，非空保留（不覆盖）。用与 sync server 同款的密码学安全随机源。
    if (_prefs.fushiApiKey.isEmpty) {
      await _prefs.setFushiApiKey(FushiSyncServer.generateToken());
    }
    // 已启用：按「跳过不重启」要求直接返回；token 已就绪且与注入值一致。
    if (_prefs.fushiApiServerEnabled) {
      return true;
    }
    await _prefs.setFushiApiServerEnabled(true);
    try {
      await startFushiApiServer();
    } on SyncServerPortInUseException {
      // startFushiApiServer 已在抛前把开关复位为 false。
      return false;
    }
    return true;
  }
}
