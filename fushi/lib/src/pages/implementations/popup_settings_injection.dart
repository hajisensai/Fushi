// TODO-895 single source of truth for the dictionary-popup WebView settings
// injection body. Both popup render paths feed the SAME popup assets and end in
// window.renderPopup(). The settings body was previously hand-copied TWICE (in-app
// _pushResults + app-outside buildFrameSettingsJs) and drifted: app-outside lost the
// dictionary font (D1), autoExpandRows (D2), and the clamped/NaN-guarded zoom
// (D3). This builder is the ONE place that emits the shared body; the two call sites
// pass their own PopupSettingsOptions for the legitimate differences (app-outside
// global-lookup class + icon-font override + hidden mine button; in-app sentence i18n
// + instant-scroll + load-more orchestration).

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:fushi/src/dictionary/dictionary_file_health.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/app_ui_font_chain.dart';
import 'package:fushi/src/models/content_font_chain.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_capture.dart'
    show CrossAppAudioCapture;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/profile/profile_settings_view.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/popup_document_skin.dart';
import 'package:fushi/src/utils/popup_theme_css.dart';
import 'package:fushi/src/lookup/lookup_audio_playback.dart'
    show lookupWordAudioEntries, lookupWordAudioPlaysNatively;
import 'package:fushi/src/reader/dictionary_font_css.dart';
import 'package:fushi/src/reader/dictionary_language_css.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/mining/mining_destination.dart';

/// Call-site-specific knobs for [buildPopupSettingsJs]. Everything that must be
/// IDENTICAL between the in-app popup and the app-outside global-lookup window
/// (theme/font/zoom/flags) is computed inside the builder; only the genuinely
/// different bits are toggled here.
class PopupSettingsOptions {
  const PopupSettingsOptions({
    this.globalLookup = false,
    this.mobileExternal = false,
    this.sentenceDraftEnabled = false,
    this.mineShortcutAction,
  });

  /// App-outside (Windows bare-WebView2 global lookup) frame. Adds the
  /// `global-lookup` document class and the monochrome icon-font override, and
  /// is what gates the popup keyboard-binding injection
  /// (`window.__fushiPopupKeyBindings`; in-app hosts get an explicit `null`).
  ///
  /// It does NOT hide `.mine-button` any more — this doc used to claim "no card
  /// mining outside the app", but that premise was retired by TODO-1188 /
  /// BUG-730 and the `display:none` was removed in BUG-774 (see the long note on
  /// `_globalLookupIconFontJs` below). Both app-outside surfaces CAN mine.
  final bool globalLookup;

  /// TODO-1065: the app-OUTSIDE / floating-subtitle popup (popup_main host). Adds
  /// the `mobile-external` document class so popup.css makes the `<html>`
  /// documentElement transparent (`html.mobile-external{background:transparent}`),
  /// killing the opaque full-viewport fill that washed the popup white over its
  /// transparent floating window. Mutually exclusive with [globalLookup] in
  /// practice (desktop bare-WebView2 vs mobile external window); the in-app popup
  /// sets neither.
  final bool mobileExternal;

  /// Whether popup.js should render the sentence-context picker. Currently gated
  /// off in both paths (kSentenceContextPickerEnabled), but the in-app path
  /// computes it from its host callbacks, so it stays a parameter.
  final bool sentenceDraftEnabled;

  /// 本表面上「点＋制卡」真正响应的键盘动作，只用来给「＋」按钮写快捷键提示
  /// （`window.i18nMineShortcutHint`）。阅读器派发的是
  /// [ShortcutAction.readerCreateCardFromPopup]，视频页 / texthooker 是
  /// [ShortcutAction.popupMineEntry]。null = 本表面没有键盘制卡派发（漫画、首页查词、
  /// 独立查词页……）→ 不写提示，绝不提示一个按了没反应的键。app 外的裸 WebView2 表面
  /// （[globalLookup]）也不传：瞬态查词覆盖窗 `WS_EX_NOACTIVATE` 收不到键盘，而它与
  /// 剪贴板面板共用同一份设置产物，分不开。
  final ShortcutAction? mineShortcutAction;
}

/// app 内弹窗口径的主题注入段（设计系统 class + `data-theme` + 全部 CSS 变量）。
///
/// 给不走 [buildPopupStaticSettingsJs] 整套设置、却要与真弹窗**同一外观**的表面用
/// ——词典样式编辑器的实时预览（`DictStylePreview`）。只注 `data-theme` 的话预览
/// 拿不到 `html.fushi-m3e` / `html.fushi-apple:not(.eink)` 与 `--md-*` 令牌，
/// 画的是早已不用的基础层样式，用户照着它调完、真弹窗是另一个样子。
String buildInAppPopupThemeVariablesJs({
  required AppModel appModel,
  required ThemeData theme,
}) => _themeVariablesJs(
  appModel: appModel,
  theme: theme,
  globalLookup: false,
  mobileExternal: false,
);

/// Builds the theme-derived CSS custom properties + `data-theme` (+ the
/// `global-lookup` document class when [globalLookup]). Shared by both paths so
/// the WebView surfaces follow the app ColorScheme identically.
///
/// 变量取值统一来自 [buildPopupThemeCssVars]（与浏览器扩展的
/// `browserExtensionThemeColors()` 同一真源）；变量名字面量保留在本模板里，
/// 供源码扫描守卫（parity guard 等）钉住「in-app 注入了哪些变量」。
String _themeVariablesJs({
  required AppModel appModel,
  required ThemeData theme,
  required bool globalLookup,
  required bool mobileExternal,
}) {
  final bool isDark = theme.brightness == Brightness.dark;
  final ColorScheme scheme = theme.colorScheme;
  final Map<String, String> vars = buildPopupThemeCssVars(
    scheme: scheme,
    // 卡面底色跟随主题 scheme.surface，override 优先级不变。
    backgroundColor: popupCardSurface(
      scheme: scheme,
      override: appModel.overrideDictionaryColor,
    ),
    surfaceContainerHigh: scheme.surfaceContainerHigh,
    dictionaryColumns: appModel.popupDictionary.popupDictionaryColumns,
  );
  // TODO-1065: mobileExternal tags the doc so popup.css `html.mobile-external`
  // turns the documentElement transparent (external popup washout fix), the
  // mobile analogue of the desktop global-lookup transparent-html rule.
  final String classLine = globalLookup
      ? "document.documentElement.classList.add('global-lookup');\n"
      : (mobileExternal
            ? "document.documentElement.classList.add('mobile-external');\n"
            : '');
  // 墨水屏模式：给 <html> 挂 eink class（popup.css 末尾的 html.eink 覆盖块吃它，
  // 纯黑白/方角/实线边框/关过渡）。用 toggle 而非 add——in-app 热槽 WebView 跨渲染
  // 持久，开关关掉后重注入必须能把 class 摘掉。标志从传入的 ThemeData 扩展读
  // （FushiEinkTheme，_buildThemeData 挂上），不走 appModel.themeNotifier——
  // 本函数在弹窗 widget 测试里会被未 initialise 的裸 AppModel 调到（late
  // themeNotifier 未初始化），theme 才是这里已有的真相源。
  final bool eink = theme.extension<FushiEinkTheme>()?.einkMode ?? false;
  final String einkLine =
      "document.documentElement.classList.toggle('eink', $eink);\n";
  final bool reducedMotion = WidgetsBinding
      .instance
      .platformDispatcher
      .accessibilityFeatures
      .disableAnimations;
  // 触屏平台（Android / iOS）：popup.css 的紧凑词典行（用户 2026-11-27「收起时更
  // 紧凑」）桌面压到 24 / 28px，触屏保留 36px 命中区，靠 html.fushi-touch 区分
  // （CSS 不能写 @media，见生成器）。
  final bool touch =
      theme.platform == TargetPlatform.android ||
      theme.platform == TargetPlatform.iOS;
  // 设计系统那几枚 class（玻璃宿主 / 实底 / Apple / M3E）由设计系统层按主题给出。
  final String skinLine = popupDocumentSkinClassJs(
    theme,
    globalLookup: globalLookup,
    mobileExternal: mobileExternal,
    eink: eink,
  );
  final String glassLine =
      '$skinLine'
      "document.documentElement.classList.toggle('fushi-reduced-motion', $reducedMotion);\n"
      "document.documentElement.classList.toggle('fushi-touch', $touch);\n";
  return '''
      $classLine      $einkLine      $glassLine      document.documentElement.setAttribute('data-theme', '${isDark ? 'dark' : 'light'}');
      document.documentElement.style.setProperty('--fushi-primary-highlight', '${vars['--fushi-primary-highlight']}');
      document.documentElement.style.setProperty('--text-color', '${vars['--text-color']}');
      document.documentElement.style.setProperty('--background-color', '${vars['--background-color']}');
      document.documentElement.style.setProperty('--fushi-card-bg-rgb', '${vars['--fushi-card-bg-rgb']}');
      document.documentElement.style.setProperty('--md-surface-container', '${vars['--md-surface-container']}');
      document.documentElement.style.setProperty('--md-surface-container-high', '${vars['--md-surface-container-high']}');
      document.documentElement.style.setProperty('--md-outline-variant', '${vars['--md-outline-variant']}');
      document.documentElement.style.setProperty('--md-on-surface-variant', '${vars['--md-on-surface-variant']}');
      document.documentElement.style.setProperty('--md-primary', '${vars['--md-primary']}');
      document.documentElement.style.setProperty('--md-on-primary', '${vars['--md-on-primary']}');
      document.documentElement.style.setProperty('--md-on-surface', '${vars['--md-on-surface']}');
      document.documentElement.style.setProperty('--md-primary-container', '${vars['--md-primary-container']}');
      document.documentElement.style.setProperty('--md-on-primary-container', '${vars['--md-on-primary-container']}');
      document.documentElement.style.setProperty('--md-secondary-container', '${vars['--md-secondary-container']}');
      document.documentElement.style.setProperty('--md-on-secondary-container', '${vars['--md-on-secondary-container']}');
      document.documentElement.style.setProperty('--md-tertiary', '${vars['--md-tertiary']}');
      document.documentElement.style.setProperty('--md-on-tertiary', '${vars['--md-on-tertiary']}');
      document.documentElement.style.setProperty('--md-tertiary-container', '${vars['--md-tertiary-container']}');
      document.documentElement.style.setProperty('--md-on-tertiary-container', '${vars['--md-on-tertiary-container']}');
      document.documentElement.style.setProperty('--md-surface-container-low', '${vars['--md-surface-container-low']}');
      document.documentElement.style.setProperty('--md-surface-container-highest', '${vars['--md-surface-container-highest']}');
      document.documentElement.style.setProperty('--md-outline', '${vars['--md-outline']}');
      document.documentElement.style.setProperty('--md-inverse-surface', '${vars['--md-inverse-surface']}');
      document.documentElement.style.setProperty('--md-inverse-on-surface', '${vars['--md-inverse-on-surface']}');
      document.documentElement.style.setProperty('--md-error', '${vars['--md-error']}');
      document.documentElement.style.setProperty('--fushi-radius-card', '${vars['--fushi-radius-card']}');
      document.documentElement.style.setProperty('--dict-columns', '${vars['--dict-columns']}');
''';
}

/// TODO-049 / TODO-895 D1: builds the JS that injects the user's DICTIONARY font
/// as a `<style id="fushi-dict-font">` element (system family names + inlined
/// `data:` URL `@font-face` for imported files). Returns an empty string when no
/// dictionary font is configured. Shared so the app-outside window applies the
/// SAME font the in-app popup does.
/// [fontUrlBuilder] 语义同 [buildPopupStaticSettingsJs]：非空则字体以 URL 引用产出，
/// 为空则内联 `data:` URL。
///
/// **必须转发**而不是写死内联：这是个公开函数，写死的话任何将来的调用方都会静默拿到
/// 几十 MB 的内联版本，而它自己完全看不出为什么慢。
String dictionaryFontStyleJs(
  AppModel appModel, {
  String Function(String safePath)? fontUrlBuilder,
}) => _dictionaryFontStyleJsMemo(appModel, fontUrlBuilder: fontUrlBuilder).js;

/// BUG-717 ③：[dictionaryFontStyleJs] 最终产物的进程内 memo。
///
/// 导入字体走 `data:` URL 内联，最终 JS 串是 MB 级；此前每次查词都重建
/// （join + jsonEncode 全串转义扫描 + 模板插值 = 数遍 MB 拷贝，全在 UI isolate），
/// 而 in-app 热槽的串级比对随后把它整个丢弃。memo 键 =
/// [DictionaryFontCss.fontListFingerprint]（启用条目的 (name, path, mtime, size)
/// 指纹 + 白名单目录，与 build 内部 data:URL 缓存同键同失效语义）：换字体 /
/// 停启用 / 文件原地覆盖 / 导入换路径 / 目录变化都会换键重建；命中时返回同一
/// 实例，零拷贝。瞬时读盘失败（[DictionaryFontCss.inlineFailureCount] 变化）的
/// 降级产物不进 memo，下次查词自然重试。
/// 一个字体投递模式的 memo 槽。
///
/// **必须按模式分槽**，不能共用一个：两种模式的产物完全不同（一个内嵌 base64
/// 字节、一个只有 URL），而两个消费者（in-app 弹窗走 URL、app 外裸 WebView2 仍走
/// 内联）在同一个进程里交替调用。共用单槽会让每次交替都 miss 并重建，而内联模式
/// 的一次重建正是几十 MB 的 base64 编码——那比不缓存还糟。
class _FontStyleMemoSlot {
  String? key;
  String value = '';
  Object token = Object();
}

final _FontStyleMemoSlot _fontStyleMemoInline = _FontStyleMemoSlot();
final _FontStyleMemoSlot _fontStyleMemoUrl = _FontStyleMemoSlot();

/// 测试用：清空两个字体 memo 槽，避免用例之间互相污染。
@visibleForTesting
void debugResetDictionaryFontStyleMemo() {
  _extensionDictionaryFontMemo = null;
  _fontStyleMemoInline
    ..key = null
    ..value = ''
    ..token = Object();
  _fontStyleMemoUrl
    ..key = null
    ..value = ''
    ..token = Object();
}

/// 词典字体的全部输入与其指纹。in-app 注入与浏览器扩展共用这一份解析，保证两边
/// 「哪些字体算数、按什么语言分流」是同一判据（BUG-1868 那类分叉的教训）。
typedef _DictionaryFontInputs = ({
  List<Map<String, dynamic>> fonts,
  List<Map<String, dynamic>> uiFonts,
  List<String> allowedDirectories,
  List<DictionaryLanguageEntry> dictionaryLanguages,
  String defaultContentLanguage,
  String fingerprint,
});

/// [view] 非 null 时（反馈 biLEesNqWb：浏览器扩展所选的非激活配置）默认内容语言与词典
/// 语言都取它，而不是 App 当前生效的设置。
_DictionaryFontInputs _resolveDictionaryFontInputs(
  AppModel appModel,
  ReaderSettings settings, {
  ProfileSettingsView? view,
}) {
  final List<Map<String, dynamic>> fonts = settings.dictionaryFonts;
  // 软件界面字体（appUi 目标）：弹窗里的界面文案节点用它，不吃词典字体。
  final List<Map<String, dynamic>> uiFonts = settings.appUiFonts;
  final List<String> allowedDirectories = <String>[
    AppStorageArea.customFonts.pathUnder(appModel.appDirectory.path),
  ];
  // 全局默认内容语言（设置 · 外观 · 排版）。前两档真值都缺时的兜底语言。
  // 与词典语言一样必须进 memo 键。
  final String defaultContentLanguage = view != null
      ? view.prefs.defaultContentLanguage
      : appModel.prefsRepo.defaultContentLanguage;
  // 内容语言字体链：词典名 -> 释义语言。memo 键必须带上它，否则用户在词典设置里
  // 改了语言、字体列表没变 -> 命中旧 memo -> 改了不生效。词典仓库没装载就抛
  // （BUG-5637），不退化成「没有词典」的兜底链。
  final List<Dictionary> dictionaries = view != null
      ? view.dictionaries
      : appModel.dictRepo.dictionaries;
  final List<DictionaryLanguageEntry> dictionaryLanguages =
      <DictionaryLanguageEntry>[
        for (final Dictionary d in dictionaries)
          DictionaryLanguageEntry(
            name: d.name,
            glossaryLanguage: d.effectiveTargetLanguage,
          ),
      ];
  final String languageFingerprint = dictionaryLanguages
      .map((DictionaryLanguageEntry e) => '${e.name}=${e.glossaryLanguage}')
      .join('|');
  return (
    fonts: fonts,
    uiFonts: uiFonts,
    allowedDirectories: allowedDirectories,
    dictionaryLanguages: dictionaryLanguages,
    defaultContentLanguage: defaultContentLanguage,
    fingerprint:
        '${DictionaryFontCss.fontListFingerprint(fonts, allowedDirectories: allowedDirectories)}|ui:${DictionaryFontCss.fontListFingerprint(uiFonts, allowedDirectories: allowedDirectories)}|$languageFingerprint|$defaultContentLanguage',
  );
}

/// 扩展弹窗词典字体的 wire 形状：[faces] 是 `{family, src, format}`（src 为相对 URL），
/// [css] 是语言分流字体链，[languages] 是词典名 -> 释义语言（popup.js 的
/// `__fushiDictionaryLanguages`）。
typedef ExtensionDictionaryFont = ({
  List<Map<String, String>> faces,
  String css,
  Map<String, String> languages,
});

/// 浏览器扩展查词弹窗的词典字体：与 in-app 弹窗同一份「词典字体」设置与语言分流。
///
/// 与 in-app 注入的三处差别都来自宿主：
///   * 字体字节走扩展端点 `GET /api/extension/fonts/dictionary?path=`（相对 URL，
///     扩展 background 补上 base 与 token）——弹窗活在网页里，没有 `fushi.local` 拦截器；
///   * `@font-face` 以结构化 [faces] 下发，扩展用 `new FontFace()` 注册，带 token 的
///     URL 不进网页可读的样式表；
///   * 兜底链挂在 `#entries-container` 而不是 `html, body`（shadow root 里没有后两者）。
///
/// 按指纹 memo：它挂在每次查词都会调用的 provider 上。
///
/// 偏好没装载就抛（扩展端点只在初始化完成后起），不当成「没配字体」。
ExtensionDictionaryFont browserExtensionDictionaryFont(AppModel appModel) =>
    _extensionDictionaryFontFrom(
      _resolveDictionaryFontInputs(
        appModel,
        ReaderFushiSource.resolveEffectiveReaderSettings(appModel),
      ),
    );

/// 反馈 biLEesNqWb：[browserExtensionDictionaryFont] 按浏览器扩展所选的**非激活**配置
/// 算——词典字体列表取 [view] 合成的阅读器设置，语言分流取 [view] 的词典与默认内容
/// 语言。该配置用到的字体路径登记进 `SyncHostAssembly.extensionProfileViewDictionaryFontPaths`，
/// 扩展随后按路径取字体字节时（`/api/extension/fonts/dictionary`）白名单认得它们。
ExtensionDictionaryFont browserExtensionDictionaryFontForView(
  AppModel appModel,
  ProfileSettingsView view,
) {
  final ReaderSettings settings = ReaderSettings.onCore(appModel.prefsRepo.core)
    ..applyPrefsSnapshot(view.prefsMap);
  appModel.syncHost.extensionProfileViewDictionaryFontPaths.addAll(
    enabledDictionaryFontPaths(settings.dictionaryFonts),
  );
  return _extensionDictionaryFontFrom(
    _resolveDictionaryFontInputs(appModel, settings, view: view),
  );
}

ExtensionDictionaryFont _extensionDictionaryFontFrom(
  _DictionaryFontInputs inputs,
) {
  final String cacheKey = '${inputs.fingerprint}|${defaultTargetPlatform.name}';
  final _ExtensionDictionaryFont? cached = _extensionDictionaryFontMemo;
  if (cached != null && cached.key == cacheKey) return cached.value;
  final ({
    String fontFamily,
    String fontFaces,
    List<String> families,
    List<DictionaryFontFaceSource> faceSources,
  })
  css = DictionaryFontCss.build(
    inputs.fonts,
    allowedDirectories: inputs.allowedDirectories,
    fontUrlBuilder: extensionDictionaryFontUrl,
  );
  final ExtensionDictionaryFont value = (
    faces: <Map<String, String>>[
      for (final DictionaryFontFaceSource face in css.faceSources)
        <String, String>{
          'family': face.family,
          'src': face.src,
          'format': face.format,
          if (face.weight != null) 'weight': face.weight!,
        },
    ],
    css: dictionaryLanguageFontCss(
      customFamilies: css.families,
      dictionaries: inputs.dictionaryLanguages,
      platform: defaultTargetPlatform,
      defaultLanguage: inputs.defaultContentLanguage,
      rootSelector: '#entries-container',
      suppressWeightSynthesis: css.faceSources.isNotEmpty,
    ),
    languages: <String, String>{
      for (final DictionaryLanguageEntry e in inputs.dictionaryLanguages)
        if ((e.glossaryLanguage ?? '').isNotEmpty) e.name: e.glossaryLanguage!,
    },
  );
  _extensionDictionaryFontMemo = (key: cacheKey, value: value);
  return value;
}

/// 扩展字体端点的相对 URL（扩展侧补 base + token）。带 `v=<mtimeUs>-<size>` 版本戳，
/// 理由同 [dictionaryFontUrl]：同名覆盖导入后 URL 必须变成新资源。
const String kExtensionDictionaryFontPath = '/api/extension/fonts/dictionary';

String extensionDictionaryFontUrl(String safePath) {
  String version = '';
  try {
    final FileStat stat = FileStat.statSync(safePath);
    if (stat.type != FileSystemEntityType.notFound) {
      version = '&v=${stat.modified.microsecondsSinceEpoch}-${stat.size}';
    }
  } catch (_) {
    // 拿不到版本不影响可用性，只是少了自动失效。
  }
  return '$kExtensionDictionaryFontPath?path=${Uri.encodeQueryComponent(safePath)}$version';
}

typedef _ExtensionDictionaryFont = ({
  String key,
  ExtensionDictionaryFont value,
});

_ExtensionDictionaryFont? _extensionDictionaryFontMemo;

({String cacheKey, Object cacheToken, String js}) _dictionaryFontStyleJsMemo(
  AppModel appModel, {
  String Function(String safePath)? fontUrlBuilder,
}) {
  final _FontStyleMemoSlot slot = fontUrlBuilder == null
      ? _fontStyleMemoInline
      : _fontStyleMemoUrl;
  // BUG: `ReaderFushiSource.readerSettings` is only populated while a book /
  // reader is open. In the app-external clipboard-lookup flow (VN / game, no
  // book), it is null, so the user's configured dictionary font was never
  // injected and popup.css's hard-coded "Hiragino Sans" fell back to the system
  // font. The dictionary font list is persisted in the DB (`dict_fonts`), so it
  // is read through a DB-backed ReaderSettings when no reader is live — the
  // overlay then applies the SAME font whether or not a book is open.
  //
  // BUG-1868：这份「当前生效的 ReaderSettings」判据**只能有一份**。字体 URL 拦截器
  // 的白名单（configuredDictionaryFontPaths）必须解析出与这里同一份设置，两边分叉
  // 就是「CSS 里引了某个字体、拦截器却回 403」的哑失败。所以取值统一走
  // [ReaderFushiSource.resolveEffectiveReaderSettings]，不要在这里重新拼一次。
  // 偏好没装载就抛（查词界面只在初始化完成后出现），不退回「不注入字体」。
  final _DictionaryFontInputs inputs = _resolveDictionaryFontInputs(
    appModel,
    ReaderFushiSource.resolveEffectiveReaderSettings(appModel),
  );
  final List<Map<String, dynamic>> fonts = inputs.fonts;
  final List<String> allowedDirectories = inputs.allowedDirectories;
  final String defaultContentLanguage = inputs.defaultContentLanguage;
  final List<DictionaryLanguageEntry> dictionaryLanguages =
      inputs.dictionaryLanguages;
  // 词头语言 = 查词来源的语言（正在读的书/视频/游戏）> 全局默认。它与释义区的
  // 词典语言是两条独立的轴，不能混用同一个值。
  final String lookupLanguage =
      resolveContentLanguage(
        explicit: appModel.currentLookupLanguage,
        globalDefault: defaultContentLanguage,
      ) ??
      '';
  final String cacheKey =
      '${inputs.fingerprint}|$lookupLanguage|${defaultTargetPlatform.name}|${LocaleSettings.currentLocale.languageTag}';
  if (cacheKey == slot.key) {
    return (cacheKey: cacheKey, cacheToken: slot.token, js: slot.value);
  }
  final int inlineFailuresBefore = DictionaryFontCss.inlineFailureCount;
  final ({
    String fontFamily,
    String fontFaces,
    List<String> families,
    List<DictionaryFontFaceSource> faceSources,
  })
  css = DictionaryFontCss.build(
    fonts,
    allowedDirectories: allowedDirectories,
    fontUrlBuilder: fontUrlBuilder,
  );
  String js = '';
  // 语言分流 CSS 现在**总是**产出（哪怕用户没配任何词典字体）——popup.css 的
  // 内建链只写了 macOS 的 Hiragino，Windows/Android/Linux 上一个存在的 CJK 家族
  // 都没有，直接掉进 sans-serif，于是由系统 locale 决定 CJK 字形（中文系统上日文
  // 词条渲染成中文字形）。这与「用户是否配了自定义字体」无关。
  final String languageCss = dictionaryLanguageFontCss(
    customFamilies: css.families,
    dictionaries: dictionaryLanguages,
    platform: defaultTargetPlatform,
    defaultLanguage: defaultContentLanguage,
    suppressWeightSynthesis: css.faceSources.isNotEmpty,
  );
  // 界面文案节点的字体（软件界面字体链）：@font-face 并进同一个 <style>，规则排在语言
  // 分流之后（同特异性靠后写胜出）。
  final ({
    String fontFamily,
    String fontFaces,
    List<String> families,
    List<DictionaryFontFaceSource> faceSources,
  })
  uiCss = DictionaryFontCss.build(
    inputs.uiFonts,
    allowedDirectories: allowedDirectories,
    fontUrlBuilder: fontUrlBuilder,
  );
  final String uiRuleCss = dictionaryUiFontCss(
    appUiFontChain(
      customFamilies: uiCss.families,
      locale: LocaleSettings.currentLocale.flutterLocale,
      platform: defaultTargetPlatform,
    ),
    suppressWeightSynthesis: uiCss.faceSources.isNotEmpty,
  );
  if (languageCss.isNotEmpty ||
      css.fontFaces.isNotEmpty ||
      uiCss.fontFaces.isNotEmpty) {
    final String styleCss =
        '${css.fontFaces}\n${uiCss.fontFaces}\n$languageCss\n$uiRuleCss';
    final String styleJson = jsonEncode(styleCss);
    // popup.js 的 dictionaryLanguageOf 读这张表，给 structured content 的逐节点
    // lang 标注一个权威来源——没有它，纯汉字的中文释义会被字符检测判成 'ja'
    // （isStringPartiallyJapanese 把汉字算日文），再被 :lang(ja) 的日文链接管。
    final String languageMapJson = jsonEncode(<String, String>{
      for (final DictionaryLanguageEntry e in dictionaryLanguages)
        if ((e.glossaryLanguage ?? '').isNotEmpty) e.name: e.glossaryLanguage!,
    });
    js =
        '''
      (function(){
        window.__fushiDictionaryLanguages = $languageMapJson;
        window.__fushiLookupLanguage = ${jsonEncode(lookupLanguage)};
        var el = document.getElementById('fushi-dict-font');
        if (!el) {
          el = document.createElement('style');
          el.id = 'fushi-dict-font';
          document.head.appendChild(el);
        }
        el.textContent = $styleJson;
      })();''';
  }
  if (DictionaryFontCss.inlineFailureCount == inlineFailuresBefore) {
    slot
      ..key = cacheKey
      ..value = js
      ..token = Object();
    return (cacheKey: cacheKey, cacheToken: slot.token, js: js);
  }
  // Do not let the outer static-settings memo pin a transient degraded result.
  // A unique token forces the next lookup to retry even though the stable font
  // fingerprint is unchanged.
  return (cacheKey: cacheKey, cacheToken: Object(), js: js);
}

/// TODO-867 P3c F1 / TODO-895 D6: the app-outside icon-font override. Forces the
/// monochrome "Segoe UI Symbol" font (which carries the audio/arrow/close glyphs)
/// and DROPS the colour-emoji font. In-app popups never call this (they keep
/// popup.css's default stack).
///
/// BUG-774 — this block USED to also inject `.mine-button{display:none}` on the
/// premise "no mining in the bare window". That premise was retired: TODO-1188
/// wired a full app-external mine path (overlay_bridge_handlers `mineEntry` /
/// `duplicateCheck` / `resolveMineSentence`, natively DEFERRED by the C++ window)
/// and BUG-730 added the clipboard-panel mine sentence, so both the clipboard
/// panel and the selection/overlay window CAN mine — popup.css even bumps
/// `html.global-lookup .mine-button:not(:disabled){opacity:1}` to keep it visible
/// on the translucent surface. The leftover `display:none !important` outlived its
/// premise and silently ate the button in both surfaces; removed so the wired
/// backend is actually reachable.
const String _globalLookupIconFontJs = '''
    (function(){
      var s = document.getElementById('fushi-overlay-style');
      if (!s) {
        s = document.createElement('style');
        s.id = 'fushi-overlay-style';
        s.textContent =
          '.audio-button,.glossary-group>summary::before{font-family:"Segoe UI Symbol","Segoe UI",sans-serif !important;}';
        document.head.appendChild(s);
      }
    })();''';

/// BUG-1139：**app 外**两个裸 WebView2 表面（瞬态查词覆盖窗 + 常驻剪贴板面板）的
/// Ctrl+滚轮内容缩放。in-app 弹窗有自己的一份（dictionary_popup_webview 的
/// `_zoomWheelJs`，就地改 `documentElement.style.zoom` 拿即时反馈），app 外**没有**，
/// 于是 Ctrl+滚轮一路落到 WebView2 自带的页面缩放上——而覆盖窗整条几何链（host 报的
/// bbox/shellRects、Dart 的窗口物理尺寸、C++ 的 window region）全按 zoom=1 的 CSS px
/// 算，ZoomFactor 不在其中任何一环，内容放大而窗口/region 不变 → 卡片被窗口边缘切掉、
/// 露出底下的应用。原生缩放已在 `global_lookup_window.cpp ConfigureWebView` 关掉，
/// 这里把 Ctrl+滚轮接回**唯一真值**「词典字号」。
///
/// 与 in-app 的关键差异（有意为之）：这里**不在 JS 侧就地改 zoom**，而是走 Dart 改
/// 「词典字号」这一唯一真值 → 整栈重渲，避免 JS 与 Dart 两处各写一份 zoom。代价是
/// 每档多一次 Dart 往返（约 1~2 帧）。
///
/// 注意这里生效的是 CSS zoom 而非按字号重排：重渲后字号最终落到本文件下方那行
/// `documentElement.style.zoom`，本仓没有任何一处用 dictionaryFontSize 生成
/// font-size CSS。几何链能跟上是因为 BUG-1139 ③ —— host 的 measureContentHeight
/// （global_lookup_host.js 的 frameContentZoom）把 CSS `zoom` 下未乘 z 的 layout px
/// 换算回 host CSS px，窗口高度与 window region 才对得上内容的视觉高度。
///
/// 步进本身不在 JS 里算：只回传**净档数**（rAF 内合帧累加，一次快滚不会打出十几次
/// 往返），夹紧与步长仍归 Dart 的 `steppedPopupZoomFontSize` / `clampPopupZoomFontSize`
/// 单一同源（TODO-1353 已有守卫），JS 侧不再镜像一份 8..72 边界。
/// `__fushiZoomWheelInstalled` 与 in-app 那份同名：同一个 realm 永远只装一套。
const String _globalLookupZoomWheelJs = '''
    (function(){
      if (window.__fushiZoomWheelInstalled) return;
      window.__fushiZoomWheelInstalled = true;
      var pendingSteps = 0;
      var flushScheduled = false;
      function flushZoomSteps(){
        flushScheduled = false;
        var steps = pendingSteps;
        pendingSteps = 0;
        if (!steps) return;
        try {
          window.flutter_inappwebview.callHandler('popupZoomFontStep', steps);
        } catch (err) {}
      }
      window.addEventListener('wheel', function(e){
        if (!e.ctrlKey) return;
        if (!e.deltaY) return;
        e.preventDefault();
        pendingSteps += (e.deltaY < 0 ? 1 : -1);
        if (flushScheduled) return;
        flushScheduled = true;
        if (typeof requestAnimationFrame === 'function') {
          requestAnimationFrame(flushZoomSteps);
        } else {
          setTimeout(flushZoomSteps, 16);
        }
      }, { passive: false });
    })();''';

// BUG-926：撤回 BUG-762 引入的触屏全量禁选注入（旧常量在粗指针 media query 下对整棵
// body 子树强制 user-select:none !important）。
// 该规则以 !important 碾平了 popup.css 已精细分区的选区设计（正文
// `-webkit-user-select:text`，交互 chrome=按钮/标签/音高行 逐元素 `none`），导致触屏
// 上词典释义**无法选中→无法复制**（1.2.0 用户报「查词界面文字无法复制」）。桌面细指针
// 因 `pointer:coarse` 不命中而幸免，故只在触屏暴露。
//
// BUG-762 担心的「长按释义→系统 ActionMode 接管→弹窗关不掉」其实已被 popup.js 的
// document click 处理器优雅化解：`__fushiSel().toString().length>0` 时先 `removeAllRanges()`
// 清原生选区再 return（点一下取消选择、再点才关窗），加上弹窗 chrome 的关闭按钮/横拖关
// 都在 WebView 之外、不受 ActionMode 阻挡——始终有退路。用整块 CSS 禁选去修一个已被 JS
// 处理的标准选中态，是修在了错误的层，代价是牺牲词典核心能力「复制释义」。
//
// 复制释义在触屏是刚需（安卓走 ActionMode 复制、iOS 走长按 callout 复制），恢复方式=
// 不再注入任何触屏 user-select/callout 抑制，回落到 popup.css 的跨平台逐元素选区分区
// （正文可选、chrome 不可选，无平台门控，触屏同样生效）。阅读器 reader_content_styles
// TODO-1279 的同款抑制**保留不动**——阅读器复制本就桌面门控（Ctrl+C / 右键均
// isWindowsPlatform），触屏确无原生选区消费者，正当性成立；弹窗恰相反。

/// BUG-712 ③：静态设置负载的两半（词条行在原模板里插在 head 与 tail 之间）。
/// head+entries+tail 的拼接顺序与拆分前的单模板逐字节一致，合并调用方
/// （全局查词栈 / 剪贴板面板）输出不变。
///
/// BUG-717 ③：[revision] 是产物的单调版本号——[buildPopupStaticSettingsJs] 每次
/// **真正重建**时全局 +1，memo 命中返回同一实例（同 revision）。in-app 热槽路径
/// 用 revision 整数比较代替原来的 [combined] MB 级全串比较判断「静态段是否要
/// 重发」，也不再常驻整串副本。
class PopupStaticSettingsJs {
  const PopupStaticSettingsJs({
    required this.head,
    required this.tail,
    required this.revision,
    required this.themeVarsJs,
  });

  final String head;
  final String tail;

  /// [head] 里的主题变量段（`data-theme` / eink class / 全部 CSS 变量含 `--dict-columns`），
  /// 单独暴露给 in-app 弹窗做**主题热切换**时只重注这一段（不重发字体/设置）。此前
  /// dictionary_popup_webview 自己维护了一份删减版拷贝（缺 eink toggle 与
  /// `--fushi-card-bg-rgb`），主题切换时漏应用；现在只有这一份。
  final String themeVarsJs;

  /// 单调递增的产物版本：同 revision ⇒ 同实例 ⇒ 同内容。只由
  /// [buildPopupStaticSettingsJs] 分配。
  final int revision;

  String get combined => '$head$tail';
}

/// THE single source of truth for the popup settings injection body. Emits the
/// shared theme vars + dictionary font + content zoom + every `window.*` flag
/// (audio, dedup/harmonic, collapse + autoExpandRows, collapsed/hidden
/// names, lookupEntries/kanjiResults, dictionary styles + custom CSS). Each call
/// site appends its own reset hooks + window.renderPopup() AFTER this body, so the
/// body intentionally does NOT call renderPopup itself.
///
/// [globalLookup] frames also receive the `global-lookup` class (in the theme vars)
/// and the monochrome icon-font override.
///
/// BUG-712 ③：本函数保持原签名与逐字节原输出（= static.head + entries + static.tail），
/// 供全局查词栈 / 剪贴板面板整帧渲染继续使用；in-app 热槽路径改用
/// [buildPopupStaticSettingsJs] + [buildPopupEntriesJs] 分开注入，静态段串级比对
/// 去重（热槽 WebView 的 window.* 状态跨渲染持久，重复注入是纯带宽/解析浪费）。
String buildPopupSettingsJs({
  required AppModel appModel,
  required ThemeData theme,
  required DictionarySearchResult result,
  required PopupSettingsOptions options,
}) {
  final PopupStaticSettingsJs staticJs = buildPopupStaticSettingsJs(
    appModel: appModel,
    theme: theme,
    options: options,
  );
  return '${staticJs.head}'
      '${buildPopupEntriesJs(result, selection: appModel.lookupSelection)}'
      '${staticJs.tail}';
}

/// 每次查词都会变化的动态负载：词条与汉字卡结果。与静态段分开注入后，热路径
/// 每次只发这一段 + renderPopup 调用。
///
/// [pending] = 这一层可见且查询确实在进行中（唯一派生点 `popupLookupPending`）：
/// popup.js 据此画加载指示器而不是「No results」（假空态）。**不再**按「结果是搜索期
/// 占位单例」推断——热槽 seed / 复位 / 停驻 realm 挂的也是那个单例，但它们是空闲，
/// 推 true 会让停驻在屏外的页面里加载动画无限循环。
///
/// [idle] = 本次推的是热槽 seed / 换词复位 / 停驻用的搜索期占位单例（既不是查询结果，
/// 也不一定在查）：popup.js 只画空占位盒，**绝不**画「No results」。换词时隐藏层先收到
/// 这个占位（pending=false，因为层还没翻可见），旧实现把它画成「未找到」留在 DOM 里，
/// 结果渲染一慢、兜底强制翻可见时用户就看到假空态（BUG-3274）。
///
/// [selection] = 当前生效的词典选择（`AppModel.lookupSelection`）。
/// **词典可见性在这里执行，popup.js 不过滤**（`DictionarySearchResult.popupJsonFor`：
/// 关掉的词典的释义 / 频率 / 音高、汉字部分关掉的词典的汉字条目）：本机新查询在引擎
/// 里就排除了，这一步对它们是原样透传；查词历史回放、对端 / 串流结果（不是按本机现在
/// 的选择查出来的）在这里摘掉。必填——没有「不说按哪份选择」就把词条交给 JS 的入口。
String buildPopupEntriesJs(
  DictionarySearchResult result, {
  required DictionarySelection selection,
  bool pending = false,
  bool idle = false,
}) {
  final String entriesJson = result.popupJsonFor(selection);
  // BUG-3274：词条 JSON 以字符串字面量交给 JSON.parse，而不是当 JS 对象字面量 eval。
  // 结果多时这一段有 MB 级（38 本词典查 トランクルーム 是 2 MB）；V8 解析 JSON 文本比
  // 解析同等体量的对象字面量快（4 倍降速实测 347 → 236 ms），且每次查词的源码都不同，
  // 吃不到脚本编译缓存。jsonEncode 产出的是合法 JS 字符串字面量。
  //
  // P1-B：in-app 弹窗在能拦截子资源的平台上大结果不走这条（见
  // [buildPopupFetchedEntriesJs]）；这条留给小结果、Linux、app 外裸 WebView2 两个
  // 表面，以及拦截投递失败后的回退。
  final String entriesJsonLiteral = jsonEncode(entriesJson);
  return '''    try { window.lookupEntries = JSON.parse($entriesJsonLiteral); } catch(e) { console.warn('[popup] lookupEntries JSON.parse failed', e); window.lookupEntries = []; }
${_popupEntriesMetaJs(result, pending: pending, idle: idle)}''';
}

/// 词条段里除词条本体以外的三项：汉字卡、`lookupPending`、`lookupIdle`。两种投递
/// 方式共用，保证「同一份结果两条路渲染出同一个页面」。
String _popupEntriesMetaJs(
  DictionarySearchResult result, {
  required bool pending,
  required bool idle,
}) {
  final String kanjiResultsJson = jsonEncode(
    result.kanjiResults.map((FushiKanjiResult k) => k.toMap()).toList(),
  );
  return '''    try { window.kanjiResults = $kanjiResultsJson; } catch(e) { window.kanjiResults = []; }
    window.lookupPending = $pending;
    window.lookupIdle = $idle;
''';
}

/// P1-B：词条 JSON 达到这个长度（UTF-16 码元）才改走拦截器投递。
///
/// 拦截投递多一次「WebView → 原生拦截器 → Dart」往返（Android 是后台线程到主线程
/// 的一跳，量级是毫秒），换掉的是 UI isolate 上对整串的 `jsonEncode` 转义扫描、平台
/// 通道上的超长脚本字符串、以及 V8 对它的整段脚本编译。几 KB 的常见结果后三项加起来
/// 远不到一毫秒，走字面量更快；MB 级（多词典大结果）时后三项是百毫秒级（见
/// [buildPopupEntriesJs] 的 BUG-3274 实测）。32K 码元落在两者之间。
const int kPopupEntriesFetchMinChars = 32 * 1024;

/// P1-B：词条 JSON **不进脚本**，由页面经宿主的资源拦截器 `fetch([url])` 取回 UTF-8
/// 字节后 `JSON.parse`，再执行 [afterEntriesJs]（全量渲染 / 增量追加及其收尾）。
///
/// 时序与令牌：本段在 `window.__fushiRenderToken = [renderToken]` **之后**执行；取回
/// 时若令牌已被更新的一次推送取代就整段作废（旧结果绝不覆盖新结果）。取回失败（拦截器
/// 不认 / 平台不放行）经 `popupEntriesFetchFailed` 告诉宿主，宿主改用字面量重推同一份
/// 结果并在本 WebView 上停用拦截投递——失败是可见的（错误日志），不会静默空白。
String buildPopupFetchedEntriesJs({
  required DictionarySearchResult result,
  required String url,
  required int renderToken,
  required bool pending,
  required bool idle,
  required String afterEntriesJs,
}) {
  final String scheme = Uri.parse(url).scheme.toLowerCase();
  final bool httpTransport = scheme == 'http' || scheme == 'https';
  return '''
    (function(){
      var token = $renderToken;
      function apply(entries){
        if (window.__fushiRenderToken !== token) return;
        window.lookupEntries = entries;
${_popupEntriesMetaJs(result, pending: pending, idle: idle)}
        $afterEntriesJs
      }
      fetch(${jsonEncode(url)}, { cache: 'no-store', credentials: 'omit' })
        .then(function(r){
          // BUG-4956：iOS / macOS 的词条 URL 是自定义 scheme，WKURLSchemeHandler
          // 交回的是非 HTTP 的 URLResponse，fetch 拿到的 status 恒为 0、ok 恒为
          // false（正文照常送达）。非 HTTP 传输没有状态码，只能以「有没有正文」
          // 判成败；http(s) 仍按状态码判。
          var httpTransport = $httpTransport;
          if (httpTransport ? !r.ok : r.status !== 0 && !r.ok) {
            throw new Error('HTTP ' + r.status);
          }
          return r.text().then(function(text){
            if (!httpTransport && !text) throw new Error('empty response');
            return text;
          });
        })
        .then(function(text){
          var entries;
          try { entries = JSON.parse(text); } catch(e) { console.warn('[popup] lookupEntries JSON.parse failed', e); entries = []; }
          apply(entries);
        })
        .catch(function(e){
          if (window.__fushiRenderToken !== token) return;
          try {
            window.flutter_inappwebview.callHandler('popupEntriesFetchFailed', token, String((e && e.message) || e));
          } catch (_) {}
        });
    })();
''';
}

/// 查词弹窗 scope 每个动作在 popup.js 里的动作 id（`fushiPopupRunAction(id)` 的参数，
/// 也是注入表 `__fushiPopupWheelBindings` / `__fushiPopupKeyBindings` 的键）。
///
/// 这是 Dart → popup.js 动作名的**唯一登记源**：两张注入表都从这张表派生，不再各写
/// 一份动作清单。它与 `ShortcutAction.actionsForScope(ShortcutScope.dictionaryPopup)`
/// 的键集相等、与 popup.js 的 `FUSHI_POPUP_ACTIONS` 值集相等，由
/// `popup_entry_wheel_binding_test` 钉死：scope 加了动作却没在这里登记，测试就红，
/// 而不是等到运行时在查词窗渲染路径上抛。此前两张表各自手写动作清单：滚轮表只写了
/// 上 / 下一个词条，设置页却按 scope 给制卡 / 发音也开了滚轮入口——绑上后指针在弹窗
/// 上滚动毫无反应。
const Map<ShortcutAction, String> popupScopeJsActionIds =
    <ShortcutAction, String>{
      ShortcutAction.popupNextEntry: 'next',
      ShortcutAction.popupPrevEntry: 'prev',
      ShortcutAction.popupMineEntry: 'mine',
      ShortcutAction.popupPlayAudio: 'audio',
      ShortcutAction.popupToggleToc: 'toc',
      ShortcutAction.popupOpenFind: 'find',
    };

/// 按 [popupScopeJsActionIds] 把 dictionaryPopup scope 全部动作编码成 popup.js 的绑定表。
Map<String, Object> _popupScopeBindingTable(
  List<Map<String, Object>> Function(ShortcutAction action) encode,
) {
  return <String, Object>{
    for (final MapEntry<ShortcutAction, String> entry
        in popupScopeJsActionIds.entries)
      entry.value: encode(entry.key),
  };
}

/// 修饰键集合 → popup.js 比对用的小写名表（排序后下发，JS 侧做全等比对）。
List<String> _popupModifierNames(Set<ModifierKey> modifiers) =>
    modifiers.map((ModifierKey m) => m.label.toLowerCase()).toList()..sort();

/// 查词弹窗 scope 的**滚轮**绑定 JSON（注入成 `window.__fushiPopupWheelBindings`）。
///
/// 指针在弹窗上时滚轮先到弹窗 WebView 的 JS，Dart 侧收不到；指针在弹窗矩形之外时
/// 由 `LookupDismissBarrier` 按宿主计划在 Dart 侧解析（`resolveDictionaryPopupWheelAction`）。
/// 两个落点执行同一批动作，所以这里把 scope **全部动作**的滚轮绑定都下发，形状：
///
/// ```json
/// {"next":[{"dir":"down","mods":["alt"]}],"prev":[{"dir":"up","mods":["alt"]}],
///  "mine":[],"audio":[]}
/// ```
///
/// `dir` 取 `WheelEvent.deltaY` 的符号，`mods` 是必须**恰好**按下的修饰键集合
/// （popup.js 侧全等比对，Alt+滚轮绝不会被 Ctrl+Alt+滚轮误触）。绑定为空时发空表，
/// popup.js 据此关掉该动作（而不是回退到默认，否则用户清空绑定等于没清）。
String popupWheelBindingsJson(FushiShortcutRegistry registry) {
  // 注册表与偏好一起装载（主进程 / 弹窗进程初始化里 loadShortcutRegistry 紧跟偏好装载），
  // 装载前读直接抛 PrefsNotLoadedError：空表在 popup.js 那边是「用户关掉了这个动作」，
  // 回落平台默认又是拿出厂值冒充用户设置，两样都不下发。
  return jsonEncode(
    _popupScopeBindingTable(
      (ShortcutAction action) => <Map<String, Object>>[
        for (final WheelBinding b in registry.bindingsFor(action).wheelBindings)
          <String, Object>{
            'dir': b.direction == WheelDirection.up ? 'up' : 'down',
            'mods': _popupModifierNames(b.modifiers),
          },
      ],
    ),
  );
}

/// 一个逻辑键在 JS `KeyboardEvent.key` 里的名字（小写归一）。
///
/// 两边各自的命名体系要对齐：Flutter 的 `keyLabel` 给的是人读的标签（`Arrow Left`、
/// `Enter`、字母是大写 `A`），JS 给的是 `ArrowLeft` / `Enter` / `a`。规则就两条——
/// 全小写 + 去掉空格，两边就重合了。空格键是唯一的例外（`keyLabel` 是 `' '`，去空格
/// 后会变成空串），显式映射成 `space`，popup.js 侧对 `e.key === ' '` 做同样的映射。
String _webKeyName(LogicalKeyboardKey key) {
  if (key == LogicalKeyboardKey.space) return 'space';
  return key.keyLabel.toLowerCase().replaceAll(' ', '');
}

/// 查词弹窗 scope 的**键盘**绑定 JSON（注入成 `window.__fushiPopupKeyBindings`）。
///
/// 形状与 [popupWheelBindingsJson] 同构，只是把 `dir` 换成 `key`：
///
/// ```json
/// {"mine":[{"key":"enter","mods":["ctrl"]}],"next":[],"prev":[]}
/// ```
///
/// 覆盖本 scope **全部动作**（制卡 + 上/下一个词条 + 播放发音），而不只是制卡——因为
/// [ShortcutScope.channels] 是按 scope 而非按 action 开通道的：只要这个 scope 开了键盘，
/// 设置页就会给它名下每个动作都渲染出「添加键盘快捷键」入口。若只有制卡真能用，词条导航
/// 那两个入口就成了「能配、按了没反应」的死绑定（`shortcut_channel_wiring_guard_test`
/// 的文件头把这种情况称为「比压根没有这个选项更糟」）。故三个动作同表下发、popup.js 统一
/// 分派。词条导航的键盘默认为空（它默认走 Alt+滚轮），但用户可以在设置里绑上。
///
/// `mods` 是必须**恰好**按下的修饰键集合（popup.js 侧全等比对，Ctrl+Enter 绝不会被
/// Ctrl+Shift+Enter 误触）。空表 = 未绑/用户清空 → popup.js 关掉该动作的键盘触发（而不是
/// 回退默认，否则「清空」等于没清）。注册表装载前读抛，理由同滚轮那条。
String popupKeyBindingsJson(FushiShortcutRegistry registry) {
  return jsonEncode(
    _popupScopeBindingTable(
      (ShortcutAction action) => <Map<String, Object>>[
        for (final InputBinding b
            in registry.bindingsFor(action).keyboardBindings)
          <String, Object>{
            'key': _webKeyName(b.key),
            'mods': _popupModifierNames(b.modifiers),
          },
      ],
    ),
  );
}

/// 「＋」按钮的制卡快捷键提示整句（如 `Create card (Ctrl+Enter)`）。[action] 为 null
/// 或该动作没有键盘绑定（用户清空 / 移动端）时返回空串，popup.js 据此不提示。取第一条
/// 键盘绑定；注册表装载前读抛，与 [popupKeyBindingsJson] 同口径。
String popupMineShortcutHint(
  FushiShortcutRegistry registry,
  TargetPlatform platform,
  ShortcutAction? action,
) {
  if (action == null) return '';
  final List<InputBinding> keys = registry.bindingsFor(action).keyboardBindings;
  if (keys.isEmpty) return '';
  return t.popup_mine_shortcut_hint(
    shortcut: joinShortcutDisplayParts(
      keys.first.displayPartsOn(platform),
      platform: platform,
    ),
  );
}

/// 目录按钮提示与目录菜单「在内容中搜索」行的按键显示（`window.__fushiPopupTocKeys`
/// = `{toc, find}`）：取 [ShortcutAction.popupToggleToc] / [ShortcutAction.popupOpenFind]
/// 当前的第一条键盘绑定，改键 / 清空后提示跟着变（清空 = 空串，popup.js 不写按了没反应的键）。
/// 所有宿主都注入（app 内由 Dart 派发，显示的仍是同一张注册表）；没注入（浏览器扩展）
/// 时 popup.js 用它内置的默认键。
String popupTocKeyHintsJson(
  FushiShortcutRegistry registry,
  TargetPlatform platform,
) {
  String hint(ShortcutAction action) {
    final List<InputBinding> keys = registry
        .bindingsFor(action)
        .keyboardBindings;
    if (keys.isEmpty) return '';
    return joinShortcutDisplayParts(
      keys.first.displayPartsOn(platform),
      platform: platform,
    );
  }

  return jsonEncode(<String, String>{
    'toc': hint(ShortcutAction.popupToggleToc),
    'find': hint(ShortcutAction.popupOpenFind),
  });
}

/// BUG-717 ③：[buildPopupStaticSettingsJs] 的产物 memo（按 options 组合分槽，
/// in-app / mobile-external / global-lookup 三类调用方互不冲刷）。命中判据是
/// 产物的**全部输入**的廉价投影：小串直接 ==（Dart == 先走 identical 短路）、
/// 词典样式 JSON 用 identical（[DictionaryPopupWebViewState.dictionaryStylesJson]
/// 以 FushiDicts.dictionaryStyles 的 map 实例身份缓存，内容变 ⇒ 新实例）、MB 级
/// 字体串用其指纹键。任一输入变化 ⇒ 重建 + 新 revision（宁可失效过度）：
///   - 换字体：fontCacheKey（(name,path,mtime,size) 指纹）；
///   - 改主题（明暗/取色/eink/词典列数/覆盖底色）：themeVarsJs 小串；
///   - 改偏好（zoom 输入/滚轮速度/绑定/音源/音量/开关/折叠隐藏名单/自定义 CSS）：
///     各自的标量或小串；
///   - 切语言：localeTag（head 内嵌全部 i18n 文案）；
///   - 换词典集：stylesJson 身份 + 折叠/隐藏名单。
class _PopupStaticSettingsMemo {
  const _PopupStaticSettingsMemo({
    required this.themeVarsJs,
    required this.fontCacheKey,
    required this.fontArtifactToken,
    required this.popupUiScale,
    required this.dictionaryFontSize,
    required this.popupWheelSpeed,
    required this.popupInstantScroll,
    required this.popupInstantScrollWheelStep,
    required this.popupInstantScrollTouchStep,
    required this.wheelBindingsJson,
    required this.popupKeyBindings,
    required this.mineShortcutHint,
    required this.tocKeyHintsJson,
    required this.audioSourcesJson,
    required this.lookupAudioVolume,
    required this.localeTag,
    required this.miningEnabled,
    required this.srsEnabled,
    required this.srsMiningToReview,
    required this.headerButtonsJson,
    required this.deduplicatePitchAccents,
    required this.harmonicFrequency,
    required this.showExpressionTags,
    required this.collapseDictionaries,
    required this.compactGlossaries,
    required this.dictionaryUnifiedStyle,
    required this.autoExpandRows,
    required this.collapsedNames,
    required this.expandedNames,
    required this.kanjiCollapsedNames,
    required this.kanjiExpandedNames,
    required this.dictionaryDisplayNames,
    required this.stylesJson,
    required this.globalDictCSS,
    required this.customDictCSSJson,
    required this.product,
  });

  final String themeVarsJs;
  final String fontCacheKey;
  final Object fontArtifactToken;
  final double popupUiScale;
  final double dictionaryFontSize;
  final double popupWheelSpeed;
  final bool popupInstantScroll;
  final double popupInstantScrollWheelStep;
  final double popupInstantScrollTouchStep;
  final String wheelBindingsJson;
  final String popupKeyBindings;
  final String mineShortcutHint;
  final String tocKeyHintsJson;
  final String audioSourcesJson;
  final String lookupAudioVolume;
  final String localeTag;
  final bool miningEnabled;
  final bool srsEnabled;
  final bool srsMiningToReview;
  final String headerButtonsJson;
  final bool deduplicatePitchAccents;
  final bool harmonicFrequency;
  final bool showExpressionTags;
  final bool collapseDictionaries;
  final bool compactGlossaries;
  final bool dictionaryUnifiedStyle;
  final int autoExpandRows;
  final String collapsedNames;
  final String expandedNames;
  final String kanjiCollapsedNames;
  final String kanjiExpandedNames;
  final String dictionaryDisplayNames;
  final String stylesJson;
  final String globalDictCSS;
  final String customDictCSSJson;
  final PopupStaticSettingsJs product;
}

final Map<String, _PopupStaticSettingsMemo> _staticSettingsMemo =
    <String, _PopupStaticSettingsMemo>{};

/// P2-E：[AppModel.effectiveCustomDictCSS] 在规则与手写 CSS 都没变时返回同一个不可变
/// Map 实例；按实例身份 memo 它的 JSON，命中判据每次查词不再整表 jsonEncode。
({Map<String, String> source, String json})? _customDictCssJsonMemo;

String _customDictCssJsonOf(Map<String, String> css) {
  final ({Map<String, String> source, String json})? cached =
      _customDictCssJsonMemo;
  if (cached != null && identical(cached.source, css)) return cached.json;
  final String json = jsonEncode(css);
  _customDictCssJsonMemo = (source: css, json: json);
  return json;
}

int _staticSettingsRevision = 0;

/// 测试专用：清空本文件的进程内 memo（字体注入串 + 静态设置产物），避免用例间
/// 互相污染。revision 计数不重置（单调性是契约）。
@visibleForTesting
void debugResetPopupSettingsInjectionCaches() {
  debugResetDictionaryFontStyleMemo();
  _staticSettingsMemo.clear();
  _customDictCssJsonMemo = null;
}

/// 静态设置负载（主题变量/词典字体/图标字体覆盖/zoom/开关/名单/词典样式/自定义
/// CSS）：只随主题、设置、词典集变化，不随查词变化。in-app 路径按产物
/// [PopupStaticSettingsJs.revision] 去重，变了才随下一次推送重发（BUG-717 ③：
/// 原先命中后仍有 4~5 遍 MB 级串拷贝/转义/比较，现在命中路径零 MB 级操作）。
/// [fontUrlBuilder] 非空时，导入字体以 URL 引用写进 `@font-face`，由宿主 WebView
/// 的资源拦截器按需供字节；为空则内联成 `data:` URL（历史行为）。
///
/// 谁传谁不传，取决于**宿主有没有能带 CORS 头的资源拦截器**：
///   - in-app 弹窗（Android / Windows）：有 `shouldInterceptRequest`，传。字体是强制
///     CORS 模式的子资源，拦截器回 `Access-Control-Allow-Origin` 才拿得到。
///   - in-app 弹窗（iOS / macOS）：只有 WKURLSchemeHandler，它构造的 URLResponse
///     带不了任何 header，字体会被 CORS 拒；只能继续内联。
///   - app 外裸 WebView2（全局查词窗 / 剪贴板面板）：字节走 native 侧另一条通道，
///     暂仍内联（见 global_lookup_render 的调用点）。
///
/// 之所以是「调用方传」而不是在这里判平台：这个函数不知道自己产出的脚本要注入进
/// 哪个宿主，而同一个平台上两类宿主的答案不同（Windows 的 in-app 能拦、裸 WebView2
/// 这条路还没接）。让宿主自己声明能力，比在这里猜宿主身份可靠。
PopupStaticSettingsJs buildPopupStaticSettingsJs({
  required AppModel appModel,
  required ThemeData theme,
  required PopupSettingsOptions options,
  String Function(String safePath)? fontUrlBuilder,
}) {
  final String themeVarsJs = _themeVariablesJs(
    appModel: appModel,
    theme: theme,
    globalLookup: options.globalLookup,
    mobileExternal: options.mobileExternal,
  );
  final ({String cacheKey, Object cacheToken, String js}) fontStyle =
      _dictionaryFontStyleJsMemo(appModel, fontUrlBuilder: fontUrlBuilder);
  final String wheelBindingsJson = popupWheelBindingsJson(
    appModel.shortcutRegistry,
  );
  // 弹窗键盘绑定只对 **app 外**的裸 WebView2 表面（全局查词窗 / 剪贴板面板）下发真值。
  // in-app 宿主显式收 `null` 关掉 JS 侧判定，键盘由 Flutter 的单一消费者派发。
  // 两边同时启用会让同一次按键跨 WebView/Flutter 边界重复制卡。
  final String popupKeyBindings = options.globalLookup
      ? popupKeyBindingsJson(appModel.shortcutRegistry)
      : 'null';
  final String mineShortcutHint = popupMineShortcutHint(
    appModel.shortcutRegistry,
    theme.platform,
    options.mineShortcutAction,
  );
  final String tocKeyHintsJson = popupTocKeyHintsJson(
    appModel.shortcutRegistry,
    theme.platform,
  );
  final PreferencesRepository prefs = appModel.prefsRepo;
  // ♪ / 自动朗读的渲染判据：已启用音频源 + 选过的 TTS 兜底声音（BUG-5944）。
  final String audioSourcesJson = jsonEncode(
    lookupWordAudioEntries(
      enabledSources: appModel.enabledAudioSources,
      prefs: prefs,
      lookupLanguage: appModel.effectiveLookupLanguage(),
    ).entries,
  );
  final String lookupAudioVolume = ReaderFushiSource
      .instance
      .lookupAudioVolumeGain
      .clamp(0.0, 1.0)
      .toStringAsFixed(4);
  final String localeTag = LocaleSettings.currentLocale.languageTag;

  final String stylesJson = DictionaryPopupWebViewState.dictionaryStylesJson();
  final String collapsedNames = jsonEncode(
    popupCollapsedDictionaryNames(appModel),
  );
  // BUG-2158：与 collapsedNames 成对的第二个名单。缺了它，popup.js 就只能在
  // 「显式折叠」和「没表态」之间二选一，用户点的「展开」无处可去。
  final String expandedNames = jsonEncode(
    popupExpandedDictionaryNames(appModel),
  );
  // 拍板台 6uasoIUvSR：汉字卡（默认折叠成一行）的逐本三态。混合词典的汉字部分有自己
  // 的一份（BUG-3573），不能复用上面两个按术语部分算的名单。
  final String kanjiCollapsedNames = jsonEncode(
    popupKanjiCardNamesIn(
      appModel.lookupViewDictionaries,
      DictionaryCollapseState.collapsed,
    ),
  );
  final String kanjiExpandedNames = jsonEncode(
    popupKanjiCardNamesIn(
      appModel.lookupViewDictionaries,
      DictionaryCollapseState.expanded,
    ),
  );
  // 词典改名：真名 -> 显示名的**旁路映射表**。popupJson 里的 `dictionary` 字段
  // 恒为真名（它同时是 CSS 作用域 key、媒体 URL 参数、隐藏/折叠/排序 key 和
  // Anki `{single-glossary-<名>}` token 的 key，替换它会静默打断上述全部），
  // popup.js 只在**渲染词典名文本**的那几处查这张表。只装真正改过名的条目。
  final String dictionaryDisplayNames = jsonEncode(
    appModel.dictRepo.displayNameOverrides,
  );
  // effective* = 可视化规则的编译产物 + 用户手写（产物在前、手写在后）。这里
  // 绝不能用裸 globalDictCSS / customDictCSS——那是编辑器回填用的原文。
  final String globalDictCSS = appModel.effectiveGlobalDictCSS;
  final String customDictCSSJson = _customDictCssJsonOf(
    appModel.effectiveCustomDictCSS,
  );

  // 「制卡」功能模块（[ModuleId.cardCreation]）总开关。关掉时 popup.js 不渲染词条头
  // 上的「+」制卡按钮与「在 Anki 中打开」↗ 按钮，也不再每次查词去问 Anki 查重——
  // 模块关掉的语义是「该模块的全部入口消失」，不是「按钮还在、点了没反应」。
  //
  // 判据放在这里（而不是各宿主的回调有无）是有意的：本 builder 是 in-app 弹窗与
  // app 外全局查词窗**共用**的唯一注入点，一处判据就同时覆盖两类表面（含 galgame
  // 浮窗），不会像散在宿主里那样漏掉一处。宿主侧「回调为 null 就不渲染」的既有契约
  // 与它正交、互不覆盖。
  final bool miningEnabled = appModel.moduleVisibility.isEnabled(
    ModuleId.cardCreation,
  );
  // 「复习」功能模块（[ModuleId.srs]，默认关）。关着时 popup.js 不渲染复习词状态标记、
  // 也不发 srsTermStatus 桥（零开销）；与制卡模块互不牵连（只想看复习状态也行）。
  final bool srsEnabled = appModel.moduleVisibility.isEnabled(ModuleId.srs);
  // 制卡此刻落进本机 Fushi 复习（[AppModel.miningDestination]，与装饰链同一来源）：这时词条头上
  // 「在 Anki 中打开」↗ 经 SrsMiningAnkiRepository.openWordInAnki 打开的正是复习状态
  // 标记（「新卡」/「复习中」）打开的同一张笔记编辑页——两颗按钮去同一个地方，popup.js
  // 据此只留状态标记一颗。
  final bool srsMiningToReview = popupOpensReviewNote(
    appModel.miningDestination,
  );

  // 词条头按钮的顺序 / 隐藏 / 额外制卡按钮（拍板台 b1JDe8McbS）。偏好层按原始串
  // memo 了解析结果，这里的 jsonEncode 只有十来个槽位。
  final String headerButtonsJson = jsonEncode(
    prefs.popupHeaderButtons.toPopupJson(),
  );

  final String slotKey =
      '${options.globalLookup}|${options.mobileExternal}'
      '|${options.sentenceDraftEnabled}'
      '|${options.mineShortcutAction?.name}';
  final _PopupStaticSettingsMemo? cached = _staticSettingsMemo[slotKey];
  if (cached != null &&
      cached.themeVarsJs == themeVarsJs &&
      cached.fontCacheKey == fontStyle.cacheKey &&
      identical(cached.fontArtifactToken, fontStyle.cacheToken) &&
      cached.popupUiScale == appModel.popupDictionary.popupUiScale &&
      cached.dictionaryFontSize == prefs.dictionaryFontSize &&
      cached.popupWheelSpeed == prefs.popupWheelSpeed &&
      cached.popupInstantScroll == prefs.popupInstantScroll &&
      cached.popupInstantScrollWheelStep == prefs.popupInstantScrollWheelStep &&
      cached.popupInstantScrollTouchStep == prefs.popupInstantScrollTouchStep &&
      cached.wheelBindingsJson == wheelBindingsJson &&
      cached.popupKeyBindings == popupKeyBindings &&
      cached.mineShortcutHint == mineShortcutHint &&
      cached.tocKeyHintsJson == tocKeyHintsJson &&
      cached.audioSourcesJson == audioSourcesJson &&
      cached.lookupAudioVolume == lookupAudioVolume &&
      cached.localeTag == localeTag &&
      cached.miningEnabled == miningEnabled &&
      cached.srsEnabled == srsEnabled &&
      cached.srsMiningToReview == srsMiningToReview &&
      cached.headerButtonsJson == headerButtonsJson &&
      cached.deduplicatePitchAccents == prefs.deduplicatePitchAccents &&
      cached.harmonicFrequency == prefs.harmonicFrequency &&
      cached.showExpressionTags == prefs.showExpressionTags &&
      cached.collapseDictionaries == prefs.collapseDictionaries &&
      cached.compactGlossaries == prefs.compactGlossaries &&
      cached.dictionaryUnifiedStyle == prefs.dictionaryUnifiedStyle &&
      cached.autoExpandRows ==
          appModel.popupDictionary.popupAutoExpandDictionaries &&
      cached.collapsedNames == collapsedNames &&
      // BUG-2158 补修：命中判据必须是产物**全部输入**的廉价投影（本类文档写死的
      // 契约）。漏掉它时「继承 → 显式展开」这一档转移不改 collapsedNames，命中判据
      // 全等 → memo 命中 → 用户点『展开』毫无反应。今天没中招只是因为
      // persistDictionary 顺带让 stylesJson 换了新实例（每次点击整个重载 native
      // 词典引擎），一旦那条被优化掉就静默失效。
      cached.expandedNames == expandedNames &&
      cached.kanjiCollapsedNames == kanjiCollapsedNames &&
      cached.kanjiExpandedNames == kanjiExpandedNames &&
      cached.dictionaryDisplayNames == dictionaryDisplayNames &&
      identical(cached.stylesJson, stylesJson) &&
      cached.globalDictCSS == globalDictCSS &&
      cached.customDictCSSJson == customDictCSSJson) {
    return cached.product;
  }

  final String fontStyleJs = fontStyle.js;
  // 反馈 2jGkpD-iD6：内容 zoom 走弹窗生效缩放（界面大小 × 弹窗缩放系数），单一取值点
  // PopupDictionaryEntry.popupUiScale；盒子尺寸仍按界面大小。
  final double zoom = DictionaryPopupWebViewState.popupContentZoom(
    appUiScale: appModel.popupDictionary.popupUiScale,
    dictionaryFontSize: prefs.dictionaryFontSize,
  );

  final String iconFontJs = options.globalLookup ? _globalLookupIconFontJs : '';
  // 跨应用语音缓存「调整句子音频」入口门控：app 外覆盖窗按本平台有没有这项能力注入
  // （Windows loopback）。Android 查词窗走 dictionary_popup_webview 的 in-app 固定块；
  // 其余 in-app 宿主不注入（undefined ⇒ popup.js 不建入口、不发探测）。
  final String crossAppAudioHostJs = options.globalLookup
      ? 'window.__fushiCrossAppAudioHost = '
            '${CrossAppAudioCapture.instance.isDesktop};'
      : '';
  // 拍板台 rf--UcsGta-overlay：app 外覆盖窗的「高级制卡」是转交主窗（点了会切到 Fushi
  // 主窗口打开对话框），提示文案照实说。按钮门控 `window.advancedMiningEnabled` 按表面
  // 走每帧 renderJs（global_lookup_render.dart），这里只给文案；app 内表面由
  // dictionary_popup_webview 的固定块写自己的 i18nCtx。
  final String advancedMiningTipJs = options.globalLookup
      ? 'window.i18nCtx = ${jsonEncode(<String, String>{'advancedMining': t.popup_advanced_mining_open_in_app})};'
      : '';
  // BUG-1139：Ctrl+滚轮内容缩放只装给 app 外裸 WebView2 表面。in-app 三个表面由
  // dictionary_popup_webview 的 _zoomWheelJs 在 onLoadStop 装同名 guard 的另一套
  // （就地 zoom + 即时反馈），两边永不同装。
  final String zoomWheelJs = options.globalLookup
      ? _globalLookupZoomWheelJs
      : '';

  final String head =
      '''
    $themeVarsJs
    $fontStyleJs
    // popupRendered is the host reveal gate. Let popup.js wait for the injected
    // custom font on cold/nested lookups, while keeping the no-custom-font path
    // synchronous.
    window.__fushiDictionaryFontsConfigured = ${fontStyleJs.isNotEmpty};
    $iconFontJs
    $zoomWheelJs
    document.documentElement.style.zoom = '${zoom.toStringAsFixed(4)}';
    window.__fushiApplyPopupViewport?.();
    // TODO-1353: Ctrl+滚轮缩放查词内容需要在 JS 侧就地重算 zoom（即时反馈），故把
    // 当前「界面大小」系数与「词典字号」暴露给弹窗（与上面 zoom 同源，每次注入刷新为
    // 最新真值）。滚轮监听器（dictionary_popup_webview 的 _zoomWheelJs，onLoadStop 装一次）
    // 读这两个全局算新字号 → 立即 documentElement.style.zoom，再回调 Dart 持久化。
    window.__fushiPopupUiScale = ${appModel.popupDictionary.popupUiScale};
    window.__fushiPopupFontSize = ${prefs.dictionaryFontSize};
    // BUG-1026: 查词弹窗滚轮速度倍率。popup.js 的 wheel 监听器把 factor 乘以它
    // （缺省 1.0）。三种 in-app 弹窗都经此 head 注入；浏览器扩展走 theme 通道另发。
    window.__fushiPopupWheelSpeed = ${prefs.popupWheelSpeed};
    // BUG-2284：墨水屏「瞬时滚动」。popup.js 的 wheel 监听读它决定滚轮是按 delta 比例
    // 连续滚（false，默认）还是每次手势跳固定距离（true）。此前该偏好只经
    // ReaderCaretScripts.setInstantScroll 走 fushiCaret 的 behavior 参数，而 caret 路径
    // 的两个分支（'instant' / 'auto'）在无 scroll-behavior:smooth 的弹窗里完全等价，
    // 滚轮路径又根本不读它——开关两端行为一致 = 用户看到的「不生效」。
    window.__fushiPopupInstantScroll = ${prefs.popupInstantScroll};
    // 瞬时滚动步长（占被滚表面视口高度的比例，clamp 0.1–1.0）：滚轮一格跳多少 /
    // 手指滑满多少跳一步。popup.js 的两条瞬时分支读它们替代原先写死的
    // POPUP_EINK_{WHEEL,TOUCH}_VIEWPORT_FRACTION（那两个常量退为缺省/非法时的回退）。
    window.__fushiPopupInstantScrollWheelStep = ${prefs.popupInstantScrollWheelStep};
    window.__fushiPopupInstantScrollTouchStep = ${prefs.popupInstantScrollTouchStep};
    // 查词弹窗 scope 全部动作的滚轮绑定（词条导航默认 Alt+滚轮下/上，制卡 / 发音
    // 默认不绑）。popup.js 的 wheel 监听读它，命中即经 fushiPopupRunAction 执行并吃掉
    // 该事件（不滚动内容）。指针在弹窗上时滚轮只到 JS，Dart 收不到，故 in-app 与
    // app 外都下发真值；浏览器扩展没有这条注入通道，用 popup.js 里的同款默认值。
    window.__fushiPopupWheelBindings = $wheelBindingsJson;
    // 查词弹窗 scope 的键盘绑定：制卡（popupMineEntry，默认 Ctrl+Enter）+ 上/下一个词条
    // （默认无键盘绑定，走 Alt+滚轮）。popup.js 的 keydown 监听读它并分派。
    // null = 本宿主由 Dart 派发，JS 侧不参与（见上方 popupKeyBindings 的注释）；
    // 浏览器扩展没有这条注入通道，读到 undefined，用 popup.js 里的同款内置默认值。
    window.__fushiPopupKeyBindings = $popupKeyBindings;
    window.audioSources = $audioSourcesJson;
    window.needsAudio = true;
    window.lookupAudioVolume = $lookupAudioVolume;
    // BUG-3311：Android 主引擎上单词音频交宿主原生播放器（不申请音频焦点）；
    // WebView <audio> 会以 GAIN_TRANSIENT_MAY_DUCK 抢焦点、让部分 ROM 把 app 自己的
    // 视频压低。见 lookupWordAudioPlaysNatively。
    window.__fushiWordAudioViaHost = $lookupWordAudioPlaysNatively;
    window.i18nNoAudioAvailable = ${jsonEncode(t.popup_no_audio_available)};
    // BUG-1908：制卡失败在浮窗里的兜底文案（宿主没给出具体原因时用）。
    // galgame 浮窗是独立 native WebView2 窗口，宿主的 Flutter toast 画在主 app 窗口上，
    // 游戏全屏时用户看不见——失败必须就地说出来。
    window.i18nMineFailed = ${jsonEncode(t.card_export_failed)};
    // BUG-3492：后台制卡（在线视频）还没落地时再点 ✓ 的就地提示。
    window.i18nMineStillQueued = ${jsonEncode(t.popup_mine_still_queued)};
    window.i18nMineMoreButtons = ${jsonEncode(t.popup_mine_more_buttons)};
    // review-gal-overlay-mine-fail：app 外查词卡上后台写卡失败、宿主还能原样重写时，
    // 原因后面接的「点 + 重试」；入口已失效时的就地说明。
    window.i18nMineRetryHint = ${jsonEncode(t.popup_mine_retry_hint)};
    window.i18nMineRetryUnavailable = ${jsonEncode(t.popup_mine_retry_unavailable)};
    // 「＋」按钮的制卡快捷键提示；空串 = 本表面没有键盘制卡派发，不提示。
    window.i18nMineShortcutHint = ${jsonEncode(mineShortcutHint)};
    window.__fushiPopupTocKeys = $tocKeyHintsJson;
    // BUG-1064：点已制卡 ✓ 的「卡片已在 Anki 中」操作面板归属。
    // true  = 宿主自己接了 `minedCardAction` JS handler，会弹 Flutter 居中对话框
    //         （dictionary_popup_webview 的三个 in-app 表面：app 内弹窗 / Android
    //         悬浮词典 / 独立查词页），popup.js 原样把点击交给宿主，行为不变。
    // false = app 外的裸 WebView2 表面（剪贴板面板 + 瞬态查词窗）。主窗在外部程序
    //         后面（甚至最小化），Flutter 对话框根本无法呈现，C++ 因此把
    //         minedCardAction 立即解析成 null——而 popup.js 旧代码把 null 当成
    //         「宿主已处理」，于是点 ✓ 彻底没反应。此时改由 popup.js 在自己的
    //         WebView 里画同款面板（数据走 findMinedMatches / openMinedNote 两根
    //         deferred 桥，动作复用 updateEntry / mineEntry）。
    // 取 !globalLookup 而不是新开参数：globalLookup 恰好就是「这一帧属于 app 外
    // 裸窗口」的既有真相。浏览器扩展不经本注入 → undefined → 同样走页内面板
    // （它的 bridge-shim 对 minedCardAction 也只回 null）。
    window.__fushiMinedCardActionNative = ${!options.globalLookup};
    window.i18nMinedCardTitle = ${jsonEncode(t.anki_mined_card_title)};
    window.i18nMinedCardSubtitle = ${jsonEncode(t.anki_mined_card_subtitle)};
    window.i18nMinedMultipleMatches = ${jsonEncode(t.anki_mined_multiple_matches(count: '{count}'))};
    window.i18nMinedActionOverwrite = ${jsonEncode(t.anki_mined_action_overwrite)};
    window.i18nMinedActionView = ${jsonEncode(t.anki_mined_action_view)};
    window.i18nMinedActionAddDuplicate = ${jsonEncode(t.anki_mined_action_add_duplicate)};
    // 反馈 E0sdqm4h-F：已制卡 ✓ 的提示——右键 / 长按是覆写 / 查看已有卡的入口。
    window.i18nMinedManageHint = ${jsonEncode(t.anki_mined_manage_hint)};
    window.i18nMinedActionCancel = ${jsonEncode(t.dialog_cancel)};
    window.i18nMinedOpenFailed = ${jsonEncode(t.anki_note_open_failed)};
    window.i18nMinedOpenNoCard = ${jsonEncode(t.anki_open_no_card)};
    // 释义来自已配对服务器时词典名旁小图标的说明（popup.js __fushiRemoteDictGlyph）。
    window.i18nRemoteDictionarySource = ${jsonEncode(t.dictionary_popup_remote_source)};
    window.i18nMinedActionFailed = ${jsonEncode(t.anki_card_action_failed)};
    // 跨应用语音缓存「调整句子音频」面板（拍板 design-cross-app-audio-trim-ui）的文案。
    // 入口门控 window.__fushiCrossAppAudioHost：app 外覆盖窗在下面按平台能力注入，
    // Android 查词窗由 dictionary_popup_webview 的 in-app 固定块注入，其余宿主不注入。
    window.i18nCrossAppAudio = ${jsonEncode(<String, String>{'button': t.popup_cross_app_audio_button, 'title': t.popup_advanced_mining_audio_section, 'hint': t.popup_cross_app_audio_hint, 'loading': t.popup_cross_app_audio_loading, 'unavailable': t.popup_cross_app_audio_unavailable, 'play': t.popup_ctx_preview_audio, 'stop': t.popup_ctx_preview_stop, 'reset': t.popup_advanced_mining_reset, 'start': t.popup_advanced_mining_audio_start, 'end': t.popup_advanced_mining_audio_end, 'cancel': t.dialog_cancel, 'mine': t.popup_cross_app_audio_mine, 'skip': t.popup_cross_app_audio_skip})};
    $crossAppAudioHostJs
    $advancedMiningTipJs
    // 「编辑例句后制卡」按钮提示。入口门控 window.__fushiPreMineSentenceEdit 不在静态段：
    // app 外覆盖窗按表面走每帧 renderJs（global_lookup_render.dart，游戏内查词卡借不了
    // 主窗、不给），Android 查词窗走 dictionary_popup_webview 的 in-app 固定块。
    window.i18nSentenceEdit = ${jsonEncode(t.popup_sentence_edit_button)};
    window.i18nCopySentence = ${jsonEncode(t.popup_header_button_copy_sentence)};
    // 目录 + 内容内搜索（popup.js 文件末那一段）的文案：window.i18nToc<名字>，带占位的
    // 保留 {name} / {count} / {term} 原样，由 JS 填。
${popupTocI18nJs()}
    // 制卡模块开关（见上方 miningEnabled 的注释）。false ⇒ popup.js 的
    // createEntryHeader 不 append「+」制卡按钮 / ↗ 在 Anki 中打开按钮，也不发查重探测。
    // 浏览器扩展没有本注入通道 → undefined ⇒ popup.js 按 `!== false` 照旧渲染。
    window.__fushiMiningEnabled = $miningEnabled;
    window.__fushiHeaderButtons = $headerButtonsJson;
    // 复习模块开关：false ⇒ popup.js 不渲染复习词状态标记、不发 srsTermStatus 桥。
    // 浏览器扩展没有本注入通道 → undefined ⇒ 照问桥，由扩展 shim 按服务端 404 退避。
    window.__fushiSrsEnabled = $srsEnabled;
    // 制卡目标 = Fushi 复习：↗ 与复习状态标记打开同一张笔记，popup.js 不再渲染 ↗。
    window.__fushiSrsMiningTarget = $srsMiningToReview;
    window.sentenceDraftEnabled = ${options.sentenceDraftEnabled};
    window._noResultsMessage = ${jsonEncode(t.no_search_results)};
    window._noResultsHint = ${jsonEncode(dictionaryLookupFileNotice(DictionaryFileHealthMonitor.instance.value) ?? t.settings_search_empty_hint)};
    window.embedMedia = true;
    window.deduplicatePitchAccents = ${prefs.deduplicatePitchAccents};
    window.i18nPitchSourceCount = ${jsonEncode(t.dictionary_pitch_source_count(count: '{count}'))};
    // 界面文案节点（popup.js uiText）挂的 lang：界面串按界面语言选字体，不吃词典内容的
    // 兜底链（反馈 9GSrEkVLai：日文链下「音调」的「调」掉字形）。
    window.__fushiUiLanguage = ${jsonEncode(localeTag)};
    window.harmonicFrequency = ${prefs.harmonicFrequency};
    window.showExpressionTags = ${prefs.showExpressionTags};
    window.collapseDictionaries = ${prefs.collapseDictionaries};
    // 对齐 Hoshi Reader Android 的 "Compact Glossaries"：popup.js 的
    // createDictionaryBlock 早就按这个全局产出「释义列表 inline + ` | ` 分隔」的
    // 紧凑 CSS（assets/popup/popup.js 的 compactCss），但此前全 app 无人给它赋值，
    // 恒 undefined = 恒关。这里补上唯一的写入点。
    window.compactGlossaries = ${prefs.compactGlossaries};
    // 词典样式统一（默认开）：popup.js 把导入词典自带的颜色按语义换成当前
    // ColorScheme 令牌（__fushiUnifyDictStyles）。值变了才就地重排已渲染的词条，
    // 每次查词都重注入的宿主不会白白把旧 DOM 再分类一遍。
    if (window.__fushiDictUnifiedStyle !== ${prefs.dictionaryUnifiedStyle}) {
      window.__fushiDictUnifiedStyle = ${prefs.dictionaryUnifiedStyle};
      window.__fushiApplyDictUnifiedStyle?.();
    }
    window.autoExpandRows = ${appModel.popupDictionary.popupAutoExpandDictionaries};
    window.collapsedDictionaryNames = $collapsedNames;
    window.expandedDictionaryNames = $expandedNames;
    window.kanjiCollapsedDictionaryNames = $kanjiCollapsedNames;
    window.kanjiExpandedDictionaryNames = $kanjiExpandedNames;
    window.i18nKanjiSection = ${jsonEncode(t.dict_category_kanji)};
    window.dictionaryDisplayNames = $dictionaryDisplayNames;
''';
  final String tail =
      '''    window.dictionaryStyles = $stylesJson;
    window.globalDictCSS = ${jsonEncode(globalDictCSS)};
    window.customDictCSS = $customDictCSSJson;
''';
  final PopupStaticSettingsJs product = PopupStaticSettingsJs(
    head: head,
    tail: tail,
    revision: ++_staticSettingsRevision,
    themeVarsJs: themeVarsJs,
  );
  _staticSettingsMemo[slotKey] = _PopupStaticSettingsMemo(
    themeVarsJs: themeVarsJs,
    fontCacheKey: fontStyle.cacheKey,
    fontArtifactToken: fontStyle.cacheToken,
    popupUiScale: appModel.popupDictionary.popupUiScale,
    dictionaryFontSize: prefs.dictionaryFontSize,
    popupWheelSpeed: prefs.popupWheelSpeed,
    popupInstantScroll: prefs.popupInstantScroll,
    popupInstantScrollWheelStep: prefs.popupInstantScrollWheelStep,
    popupInstantScrollTouchStep: prefs.popupInstantScrollTouchStep,
    wheelBindingsJson: wheelBindingsJson,
    popupKeyBindings: popupKeyBindings,
    mineShortcutHint: mineShortcutHint,
    tocKeyHintsJson: tocKeyHintsJson,
    audioSourcesJson: audioSourcesJson,
    lookupAudioVolume: lookupAudioVolume,
    localeTag: localeTag,
    miningEnabled: miningEnabled,
    srsEnabled: srsEnabled,
    srsMiningToReview: srsMiningToReview,
    headerButtonsJson: headerButtonsJson,
    deduplicatePitchAccents: prefs.deduplicatePitchAccents,
    harmonicFrequency: prefs.harmonicFrequency,
    showExpressionTags: prefs.showExpressionTags,
    collapseDictionaries: prefs.collapseDictionaries,
    compactGlossaries: prefs.compactGlossaries,
    dictionaryUnifiedStyle: prefs.dictionaryUnifiedStyle,
    autoExpandRows: appModel.popupDictionary.popupAutoExpandDictionaries,
    collapsedNames: collapsedNames,
    expandedNames: expandedNames,
    kanjiCollapsedNames: kanjiCollapsedNames,
    kanjiExpandedNames: kanjiExpandedNames,
    dictionaryDisplayNames: dictionaryDisplayNames,
    stylesJson: stylesJson,
    globalDictCSS: globalDictCSS,
    customDictCSSJson: customDictCSSJson,
    product: product,
  );
  return product;
}

/// 词典管理里逐本设成「折叠」的词典名：查词弹窗（`collapsedDictionaryNames`）与复习卡面
/// 释义页共用这一个真相源。作品会话里按作品配置的视图（[AppModel.lookupViewDictionaries]），
/// 与弹窗按会话视图出结果同一口径。
List<String> popupCollapsedDictionaryNames(AppModel appModel) => appModel
    .lookupViewDictionaries
    .where((d) => d.isCollapsed(JapaneseLanguage.instance))
    .map((d) => d.name)
    .toList();

/// 汉字卡折叠态为 [state] 的词典名（拍板台 6uasoIUvSR）：查词弹窗
/// （`kanjiCollapsedDictionaryNames` / `kanjiExpandedDictionaryNames`）与浏览器扩展
/// theme 通道共用这一个判据（[Dictionary.kanjiCardCollapseStateFor]）。
List<String> popupKanjiCardNamesIn(
  Iterable<Dictionary> dictionaries,
  DictionaryCollapseState state,
) => <String>[
  for (final Dictionary d in dictionaries)
    if (d.isInKanjiSection &&
        d.kanjiCardCollapseStateFor(JapaneseLanguage.instance) == state)
      d.name,
];

/// 词典管理里逐本设成「展开」的词典名（BUG-2158 三态里优先级最高的一档）：查词弹窗
/// （`expandedDictionaryNames`）与复习卡面释义页共用这一个真相源。
List<String> popupExpandedDictionaryNames(AppModel appModel) => appModel
    .lookupViewDictionaries
    .where((d) => d.isExplicitlyExpanded(JapaneseLanguage.instance))
    .map((d) => d.name)
    .toList();

/// 弹窗词条头的「在 Anki 中打开」↗ 是不是打开复习笔记（只留复习状态标记一颗）：只看卡是否真落进
/// **本机**复习（[MiningDestination.landsInLocalReview]）。转发给已配对设备时卡在主机，↗ 仍是
/// Anki 的那颗（经转发仓库委派本地 Anki），即便本机挖词目标是复习。
bool popupOpensReviewNote(MiningDestination destination) =>
    destination.landsInLocalReview;

/// 查词弹窗目录 + 内容内搜索的文案注入（`window.i18nToc<名字>`）。占位符 `{name}` /
/// `{count}` / `{term}` 是字面文字（不是 slang 参数），原样留给 popup.js 填。浏览器扩展不经本注入，popup.js 用内置英文兜底。
String popupTocI18nJs() {
  final Map<String, String> strings = <String, String>{
    'ButtonTip': t.popup_toc_button_tip,
    'AllMenuTitle': t.popup_toc_all_title,
    'DictMenuTitle': t.popup_toc_dict_title,
    'SearchInDict': t.popup_toc_search_in_dict,
    'SearchInContent': t.popup_toc_search_in_content,
    'SourceTags': t.popup_toc_source_tags,
    'SourceAnchors': t.popup_toc_source_anchors,
    'SourceLayout': t.popup_toc_source_layout,
    'NoStructure': t.popup_toc_no_structure,
    'ContextHint': t.popup_toc_context_hint,
    'ItemCount': t.popup_toc_item_count,
    'FindPlaceholder': t.popup_find_placeholder,
    'FindPrev': t.popup_find_prev,
    'FindNext': t.popup_find_next,
    'FindClose': t.popup_find_close,
    'ModeAll': t.popup_find_mode_all,
    'ModeHits': t.popup_find_mode_hits,
    'ScopeTitle': t.popup_find_scope_title,
    'ScopeAll': t.popup_find_scope_all,
    'ScopeEntry': t.popup_find_scope_entry,
    'HitCount': t.popup_find_hit_count,
    'OutOfScope': t.popup_find_out_of_scope,
    'NoMatches': t.popup_find_no_matches,
    'FoldedCount': t.popup_find_folded,
  };
  final StringBuffer sb = StringBuffer();
  strings.forEach((String name, String value) {
    sb.writeln('    window.i18nToc$name = ${jsonEncode(value)};');
  });
  return sb.toString();
}
