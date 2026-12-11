/// 弹窗 / 悬浮词典入口域（架构重构 F7 第三轮）：Android app 外查词（`:popup` 进程）与悬浮
/// 词典 engine 的热复用对账、主进程回前台时重读弹窗写回的偏好、「在弹窗里查这个词」路由，
/// 以及查词弹窗外观 / 词典 CSS 的输入（in-app 弹窗注入与浏览器扩展下发同源）。
///
/// 进程级、每个 [AppModel] 一份（`AppModel.popupDictionary`；Riverpod 侧经
/// `popupDictionaryEntryProvider` 取）。冷启动装载本身（`_initialiseDictionaryPopupSteps`）
/// 留在 AppModel 的启动任务表：它写的是 AppModel 自己的库会话 / 目录 / 主题槽位。
library;

import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:fushi/src/dictionary/dict_style_rules.dart';
import 'package:fushi_engine/dictionary/effective_lookup_size.dart';
import 'package:fushi/src/lookup/popup_ui_scale.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/browser_extension_host.dart'
    show
        PopupAppearanceInputs,
        PopupDictionaryCssInputs,
        PopupDictionaryStyleSource;
import 'package:fushi/src/models/dictionary_lookup_service.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/popup_dictionary_page.dart';
import 'package:fushi/src/pages/implementations/popup_settings_injection.dart'
    show
        ExtensionDictionaryFont,
        browserExtensionDictionaryFont,
        browserExtensionDictionaryFontForView,
        popupKanjiCardNamesIn;
import 'package:fushi/src/profile/profile_settings_view.dart';
import 'package:fushi/src/reader/dictionary_style_css.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/popup_theme_css.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';

/// 弹窗 / 悬浮词典入口：见文件头。通知（弹窗写回的偏好重读后）接到 AppModel 的全局广播。
class PopupDictionaryEntry extends ChangeNotifier
    implements PopupDictionaryStyleSource {
  PopupDictionaryEntry(this._app);

  final AppModel _app;

  PreferencesRepository get _prefs => _app.prefsRepo;
  ThemeNotifier get _theme => _app.themeNotifier;
  DictionaryRepository get _dictionaries => _app.dictRepo;
  DictionaryLookupService get _lookup => _app.dictionaryLookup;

  // ── 进程身份 ─────────────────────────────────────────────────────────

  bool _isDictionaryPopupProcess = false;

  /// 本实例跑在 Android `:popup` 进程 / 悬浮词典 engine（`initialiseForDictionaryPopup`）里。
  bool get isDictionaryPopupProcess => _isDictionaryPopupProcess;

  /// `initialiseForDictionaryPopup` 冷启动一进来就标记：之后的词典装载（BUG-5489 文件状态
  /// 判定）要知道自己在 `:popup` 进程里，不去写主进程那份数据位置取证环。
  void markDictionaryPopupProcess() => _isDictionaryPopupProcess = true;

  // ── 跨进程对账 ───────────────────────────────────────────────────────

  /// Android app 外查词（`:popup` 进程）热复用前的跨进程对账：常驻进程只在冷启动
  /// 装载一次状态，主进程之后的改动它都看不见。两件事：
  ///
  /// 1. 偏好：[PreferencesRepository.refreshFromDbIfChanged]（`prefs_version` 一行读门控）；
  ///    变过时登记的镜像一并重放——按主进程发布的作品会话重新镜像、把本地音频库句柄重新推给
  ///    原生侧。
  /// 2. 词典元数据（顺序 / 启用 / 折叠 / 改名 / 增删）：住在 `dictionary_metadata`
  ///    表、不抬 `prefs_version`，以前只在冷启动读一次——主进程「词典管理」改完，
  ///    app 外查词要杀进程才生效（BUG-3662）。变了就重载引擎、清查词缓存。
  ///
  /// 返回偏好是否变过。
  Future<bool> refreshForWarmDictionaryPopup() async {
    final bool prefsChanged = await _prefs.refreshFromDbIfChanged();
    if (await _dictionaries.reloadMetadataIfChangedInDb()) {
      await _lookup.reloadEngine();
      _dictionaries.clearDictionaryResultsCache();
      _app.requestDictionarySearchAgain();
    }
    return prefsChanged;
  }

  /// 主进程回到前台时重读查词弹窗（`:popup` 进程）会写的偏好行（BUG-4289，见
  /// [PreferencesRepository.popupWrittenKeys]）。只在初始化完成后调（main.dart 回到前台
  /// 的那一处先过 `isInitialised` 门）；没装载就读抛。
  Future<void> reloadPopupWrittenPrefs() async {
    if (_isDictionaryPopupProcess) return;
    if (await _prefs.reloadPopupWrittenPrefs()) notifyListeners();
  }

  // ── 「在弹窗里查这个词」 ─────────────────────────────────────────────

  /// 制卡器增强（查这个词 / 分词 / 暂存）的「在弹窗里查」：Android 走 `fushi://lookup`
  /// 拉起 `:popup` 进程，其余平台在根 Navigator 上开 in-app 弹窗。
  Future<void> openPopupDictionaryLookup({required String searchTerm}) async {
    final String trimmed = searchTerm.trim();
    if (trimmed.isEmpty) return;
    if (!isAndroidPlatform) {
      final BuildContext? ctx = _app.navigatorKey.currentContext;
      if (ctx == null || !ctx.mounted) return;
      await showAppDialog(
        context: ctx,
        builder: (BuildContext dialogContext) => FushiDialogFrame(
          maxWidth: 520,
          maxHeightFactor: 0.80,
          insetPadding: const EdgeInsets.all(24),
          scrollable: false,
          child: PopupDictionaryPage(
            searchTerm: trimmed,
            lookupEventSource: SrsLookupSource.global,
            closeInApp: () => Navigator.of(dialogContext).pop(),
          ),
        ),
      );
      return;
    }
    final Uri uri = Uri(
      scheme: 'fushi',
      host: 'lookup',
      queryParameters: <String, String>{'word': trimmed},
    );
    final bool launched = await launchUrl(uri);
    if (!launched) {
      debugPrint('[fushi] Failed to launch popup dictionary for: $trimmed');
    }
  }

  // ── 弹窗外观 / 词典 CSS 输入 ─────────────────────────────────────────

  /// 查词弹窗**内容与弹窗 Dart 侧元素**的生效缩放 = 界面大小 × 弹窗缩放系数。所有弹窗
  /// 宿主（内容 zoom 注入、顶栏按钮、`:popup` 进程）只从这里取，不各自乘一份。弹窗盒子
  /// 尺寸仍按界面大小算（见 `lookup/popup_ui_scale.dart`）。
  double get popupUiScale => resolvePopupUiScale(
    appUiScale: _theme.appUiScale,
    popupScaleFactor: _prefs.popupUiScale,
  );

  /// TODO-1357: 查词弹窗「列数 / 自动展开词典数」的平台三态默认解析（纯函数，供守卫）。
  /// - 用户显式设过（[hasExplicit]）→ 一律遵从其存储值 [stored]（尊重用户）。
  /// - 从未设过：桌面（pointer:fine，[isDesktop]）→ [desktopDefault]；
  ///   移动端窄屏 → [mobileDefault]（不硬塞多列 / 多词典，避免窄屏挤爆）。
  /// [desktopDefault] / [mobileDefault] 让列数与自动展开数各定各的平台默认（列数封顶更
  /// 宽松、由 popup.js 视口收敛兜底；自动展开数保守）。
  static int resolvePopupDesktopDefault({
    required bool hasExplicit,
    required int stored,
    required bool isDesktop,
    int desktopDefault = 2,
    int mobileDefault = 1,
  }) => hasExplicit ? stored : (isDesktop ? desktopDefault : mobileDefault);

  /// TODO-1357: 查词弹窗默认「最多列数」（桌面 / 移动均未设 3 / 显式遵从）。列数是
  /// 「自动填充、封顶用户值」——真实生效列数由 popup.js 的视口收敛（每列 ≥170px）算出，
  /// 故默认统一放宽到 3（宽屏 / 宽屏手机铺满、窄屏自动收回，不再硬塞挤爆）。所有
  /// `--dict-columns` 注入点（本类 / dictionary_popup_webview /
  /// popup_settings_injection）都读本 getter，平台默认在此单点收口。
  int get popupDictionaryColumns => popupDictionaryColumnsIn(_prefs);

  /// [popupDictionaryColumns] 按给定偏好算（浏览器扩展所选配置的只读视图用）。
  static int popupDictionaryColumnsIn(PreferencesRepository prefs) =>
      resolvePopupDesktopDefault(
        hasExplicit: prefs.hasExplicitPopupDictionaryColumns,
        stored: prefs.popupDictionaryColumns,
        isDesktop: isDesktopPlatform,
        desktopDefault: 3,
        mobileDefault: 3,
      );

  /// 自动展开默认「第一行铺满即展开」（用户拍板 2026-07-14）：未显式设过时默认 1 **行**，
  /// popup.js 再乘当前有效列数（`autoExpandCount` = rows × cols），所以展开本数天然
  /// 跟随列数——列数 3 就是第一行那 3 本，列数改了默认也跟着改，正是拍板的语义。
  ///
  /// BUG-1271：本默认值原本返回 [popupDictionaryColumns]。拍板当时这个偏好的单位是
  /// 「本数」，返回列数 = 「第一行铺满」是对的；TODO-845 之后把单位改成了「行数」，
  /// 却没换算这个默认值，于是它变成 cols **行** × cols 列 = cols² 本 —— 出厂默认
  /// （列数 3）从意图的 3 本膨胀成 9 本，列数调到 4 就是 16 本。单位是行，「第一行
  /// 铺满」就只能写 1。
  ///
  /// 用户显式设过一律遵从其存储值（存量显式值仍按旧「本数」语义写入，会被当成行数
  /// 读，见 BUG-1271 备注；滑块可见可自调，故不做静默数据迁移）。
  int get popupAutoExpandDictionaries =>
      _prefs.hasExplicitPopupAutoExpandDictionaries
      ? _prefs.popupAutoExpandDictionaries
      : 1;

  /// 浏览器扩展弹窗的「有效最大宽高」（跟随 app 内 / 解锁后独立）。
  /// 浏览器扩展主题变量下发的 `--fushi-popup-max-*` 读它。
  LookupSize get extensionPopupEffectiveSize =>
      extensionPopupEffectiveSizeIn(_prefs);

  /// [extensionPopupEffectiveSize] 按给定偏好算（同 [popupDictionaryColumnsIn]）。
  static LookupSize extensionPopupEffectiveSizeIn(
    PreferencesRepository prefs,
  ) => effectiveLookupSize(
    independent: prefs.extensionPopupIndependentSize,
    sceneWidth: prefs.extensionPopupMaxWidth,
    sceneHeight: prefs.extensionPopupMaxHeight,
    sharedWidth: prefs.popupMaxWidth,
    sharedHeight: prefs.popupMaxHeight,
  );

  /// BUG-1718：浏览器扩展查词弹窗「CSS 尾段」的输入
  /// （`BrowserExtensionHost.browserExtensionPopupDictionaryCss` 按它组装、按输入复用实例）：
  /// 词典包自带 CSS（`FushiDicts.dictionaryStyles`）+ 可视化规则的编译产物与用户全局 / 单典
  /// 自定义 CSS + 词典改名（v95）+ 词典字体，与 in-app 弹窗注入的 `window.dictionaryStyles` /
  /// `globalDictCSS` / `customDictCSS` 同源（popup_settings_injection 的 tail 段）。
  @override
  PopupDictionaryCssInputs activePopupDictionaryCssInputs() {
    // 与 in-app 注入同源：扩展也必须吃到可视化规则的编译产物，否则同一份
    // popup.js 在两个宿主里呈现不一致。
    final Map<String, String> styles = FushiDicts.dictionaryStyles;
    final String globalCss = _app.effectiveGlobalDictCSS;
    final Map<String, String> customCss = _app.effectiveCustomDictCSS;
    // 词典改名（v95）：必须一并进缓存判定——否则改完名命中旧实例、
    // revision 不变，扩展永远拉不到新名。
    final Map<String, String> displayNames = _dictionaries.displayNameOverrides;
    // 词典字体：与 in-app 弹窗同一份「词典字体」设置（按指纹 memo，未变时返回同一实例）。
    final ExtensionDictionaryFont font = browserExtensionDictionaryFont(_app);
    return (
      styles: styles,
      globalCss: globalCss,
      customCss: customCss,
      displayNames: displayNames,
      fontFaces: font.faces,
      fontCss: font.css,
      fontLanguages: font.languages,
    );
  }

  /// 反馈 biLEesNqWb：[activePopupDictionaryCssInputs] 按浏览器扩展所选的**非激活**配置算：
  /// 可视化样式规则 / 全局与单典自定义 CSS / 词典改名 / 词典字体都取 [view]；词典包自带的
  /// styles.css 是已装词典的文件（全局事实），与 App 共用。
  @override
  PopupDictionaryCssInputs popupDictionaryCssInputsForView(
    ProfileSettingsView view,
  ) {
    final List<DictStyleRule> rules = decodeDictStyleRules(
      view.prefs.dictStyleRulesRaw,
    );
    final ExtensionDictionaryFont font = browserExtensionDictionaryFontForView(
      _app,
      view,
    );
    return (
      styles: FushiDicts.dictionaryStyles,
      globalCss: mergeGeneratedAndAuthoredCss(
        buildGlobalDictStyleCss(rules),
        view.prefs.globalDictCSS,
      ),
      customCss: compileCustomDictCss(rules, view.prefs.customDictCSS),
      displayNames: dictionaryDisplayNameOverridesOf(view.dictionaries),
      fontFaces: font.faces,
      fontCss: font.css,
      fontLanguages: font.languages,
    );
  }

  /// 浏览器扩展查词弹窗外观的输入（`BrowserExtensionHost.browserExtensionThemeColors` 按它
  /// 组装 CSS 变量）：App 当前生效的主题、弹窗列数 / 字号 / 尺寸 / 滚动 / 滑动关闭 / 显示
  /// 偏好与用户覆盖色——与 in-app 弹窗注入同源。
  @override
  PopupAppearanceInputs activePopupAppearance() => (
    theme: _theme,
    dictionaryColumns: popupDictionaryColumns,
    dictionaryFontSize: _prefs.dictionaryFontSize,
    popupSize: extensionPopupEffectiveSize,
    swipeToClose: ReaderFushiSource.instance.enableSwipeToClose,
    wheelSpeed: _prefs.popupWheelSpeed,
    instantScroll: _prefs.popupInstantScroll,
    instantScrollWheelStep: _prefs.popupInstantScrollWheelStep,
    displayPrefs: _activePopupDisplayPrefs,
    einkMode: _theme.einkMode,
    overrideDictionaryColor: _app.overrideDictionaryColor,
  );

  /// App 当前生效的查词弹窗显示偏好（与 popup_settings_injection 注入 in-app 弹窗的同一批
  /// 值同源），随 theme 下发给浏览器扩展（BUG-4935）。
  PopupDisplayPrefs get _activePopupDisplayPrefs {
    final List<Dictionary> dictionaries = _app.lookupViewDictionaries;
    return (
      dedupPitch: _prefs.deduplicatePitchAccents,
      harmonicFrequency: _prefs.harmonicFrequency,
      showExpressionTags: _prefs.showExpressionTags,
      collapseDictionaries: _prefs.collapseDictionaries,
      compactGlossaries: _prefs.compactGlossaries,
      autoExpandRows: popupAutoExpandDictionaries,
      collapsedDictionaryNames: _popupCollapsedNamesOf(dictionaries),
      expandedDictionaryNames: _popupExpandedNamesOf(dictionaries),
      kanjiCollapsedDictionaryNames: popupKanjiCardNamesIn(
        dictionaries,
        DictionaryCollapseState.collapsed,
      ),
      kanjiExpandedDictionaryNames: popupKanjiCardNamesIn(
        dictionaries,
        DictionaryCollapseState.expanded,
      ),
    );
  }

  /// 词典管理里逐本「折叠」/「展开」的词典名（BUG-2158 三态），与 in-app 弹窗注入的
  /// `collapsedDictionaryNames` / `expandedDictionaryNames` 同一判据（BUG-4935 扩展下发）。
  static List<String> _popupCollapsedNamesOf(List<Dictionary> dictionaries) =>
      dictionaries
          .where((Dictionary d) => d.isCollapsed(JapaneseLanguage.instance))
          .map((Dictionary d) => d.name)
          .toList(growable: false);

  static List<String> _popupExpandedNamesOf(List<Dictionary> dictionaries) =>
      dictionaries
          .where(
            (Dictionary d) => d.isExplicitlyExpanded(JapaneseLanguage.instance),
          )
          .map((Dictionary d) => d.name)
          .toList(growable: false);

  /// 反馈 biLEesNqWb：[activePopupAppearance] 按浏览器扩展所选的**非激活**配置算
  /// ——主题、弹窗列数 / 字号 / 尺寸 / 滚动 / 滑动关闭 / 音调去重都取 [view]；墨水屏是设备
  /// 设置（不随配置走），视图里就是 live 值。
  @override
  PopupAppearanceInputs popupAppearanceForView(ProfileSettingsView view) {
    final PreferencesRepository p = view.prefs;
    final ThemeNotifier theme = ThemeNotifier.profileView(
      _theme,
      view.prefsMap,
    );
    return (
      theme: theme,
      dictionaryColumns: popupDictionaryColumnsIn(p),
      dictionaryFontSize: p.dictionaryFontSize,
      popupSize: extensionPopupEffectiveSizeIn(p),
      swipeToClose: ReaderFushiSource.instance.enableSwipeToCloseIn(
        view.prefsMap,
      ),
      wheelSpeed: p.popupWheelSpeed,
      instantScroll: p.popupInstantScroll,
      instantScrollWheelStep: p.popupInstantScrollWheelStep,
      displayPrefs: (
        dedupPitch: p.deduplicatePitchAccents,
        harmonicFrequency: p.harmonicFrequency,
        showExpressionTags: p.showExpressionTags,
        collapseDictionaries: p.collapseDictionaries,
        compactGlossaries: p.compactGlossaries,
        autoExpandRows: p.popupAutoExpandDictionaries,
        collapsedDictionaryNames: _popupCollapsedNamesOf(view.dictionaries),
        expandedDictionaryNames: _popupExpandedNamesOf(view.dictionaries),
        kanjiCollapsedDictionaryNames: popupKanjiCardNamesIn(
          view.dictionaries,
          DictionaryCollapseState.collapsed,
        ),
        kanjiExpandedDictionaryNames: popupKanjiCardNamesIn(
          view.dictionaries,
          DictionaryCollapseState.expanded,
        ),
      ),
      einkMode: theme.einkMode,
      overrideDictionaryColor: _app.overrideDictionaryColor,
    );
  }
}
