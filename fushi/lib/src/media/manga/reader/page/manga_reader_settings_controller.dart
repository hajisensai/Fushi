/// 漫画阅读页的阅读设置（L4 拆漫画页 State 第三轮 2/2）：本章生效的阅读器偏好、
/// 页内运行时开关（单双页偏好、方向、会话缩放、识别框、台词文字条）、翻页动画、
/// 阅读设置侧栏与快捷设置面板，以及「改了设置之后重读本书覆盖、重应用」。
///
/// 原先散在 `_MangaFushiPageState` 里：字段 `_readerPreferences`、`_spreadPreference`、
/// `_spreadDirection`、`_pendingSpreadDirection`、`_zoomPercent`、`_zoomSensitivity`、
/// `_pageAnimation` / `_pageAnimationSpeed` / `_pageTurnFollowDrag` / `_swipeSensitivity`、
/// `_motionEnabled`、`_spreadOffset`、`_widePageSolo`、`_showOcrBoxes`、
/// `_readerSettingsOpen` / `_readerLookupOpen`；方法 `_showReaderSettings`、
/// `_showQuickSettings`、`_reapplyReaderPreferences`、`_setSpreadPreference`、
/// `_cycleSpreadPreference`、`_setSpreadDirection`、`_patchReaderOverride`、
/// `_setZoomPercent`、`_readPageTurnPreferences`、`_pushPageAnimationToJs`、
/// `_setPageTurnSettings`、`_toggleOcrBoxes`、`_toggleTextStrip`、
/// `_showControlLayoutEditor`、`_syncAutoScrollPause`，以及由偏好派生的
/// `_tapZonePaging` / `_tapZoneLayout` / `_background` / `_backgroundColor` /
/// `_backgroundCssValue` / `_effectivePageAnimation` / `_restZoomPercent` /
/// `_textStripLayout`。
///
/// 跨页排布（阅读模式、跨页序列）不归这里：重应用偏好时经 [MangaReaderSettingsHost]
/// 交给翻页导航重排、重装窗口文档。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/manga_bubble_focus_js.dart'
    show MangaTextStripLayout;
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/manga_spread_model.dart'
    show MangaSpreadPreference, MangaSpreadPreferenceKey;
import 'package:fushi/src/media/manga/manga_swipe_thresholds.dart';
import 'package:fushi/src/media/manga/manga_view_prefs.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout_editor.dart'
    show showMangaControlLayoutEditorSheet;
import 'package:fushi/src/media/manga/reader/manga_reader_quick_settings_sheet.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_settings_sheet.dart';
import 'package:fushi/src/media/manga/reader/page/manga_chapter_loader.dart'
    show MangaLoadedSettings;
import 'package:fushi/src/media/manga/reader/page/manga_fullscreen_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_panel_navigator.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_ocr_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_page_pure.dart'
    show mangaResolveReaderMode;
import 'package:fushi/src/models/fushi_reader_palette.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show isEinkTheme;
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show FushiSnackBar;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/screen_wakelock.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:material_ui/material_ui.dart';

/// 阅读设置控制器向页面要的东西：页面还在不在、弹面板的 context、书行与正文、
/// 当前阅读模式、往正文 WebView 推脚本，以及「偏好变了之后跨页怎么重排」这几步。
abstract interface class MangaReaderSettingsHost {
  /// 页面还挂着（`State.mounted`）。
  bool get settingsHostAlive;

  /// 弹面板 / 提示用的 context。
  BuildContext get settingsHostContext;

  /// 当前书行（本书覆盖按它的 uid 存；没有 uid 时不弹设置）。
  EpubBookRow? get settingsHostBookRow;

  /// 当前正文；没装好时不重应用偏好。
  MokuroPayload? get settingsHostPayload;

  /// 当前生效的阅读模式（快捷设置面板据此显示单双页那一行）。
  MangaReadingMode get settingsHostMode;

  /// 在正文 WebView 里跑一段脚本（WebView 不在时为 null）。
  Future<Object?>? settingsHostEvaluateJavascript(String source);

  /// 设置字段变了：页面重建。
  void settingsHostChanged();

  /// 「OCR 设置」一节的正文（阅读设置侧栏底部）。
  Widget settingsHostOcrSettings();

  /// 工具栏布局（窄窗 / 宽窗各一份）的读写，布局编辑器用。
  MangaControlLayout settingsHostControlLayoutFor({required bool compact});
  Future<void> settingsHostSetControlLayoutFor({
    required bool compact,
    required MangaControlLayout layout,
  });

  /// 偏好重读后按 [nextMode] 与新的跨页偏移重排跨页（同步，与设置字段同一帧换上）。
  /// 返回是否真的重排了（阅读模式或跨页偏移变了）。
  bool settingsHostRelayout(
    MangaReadingMode nextMode, {
    required bool spreadOffsetChanged,
  });

  /// 偏好重读后的非文档副作用（音量键翻页、超分开关）。
  void settingsHostPreferencesApplied(MangaReaderPreferences preferences);

  /// 偏好重读收尾：重排过就按新跨页整窗重装，否则只在窗口文档真的变了时重装；
  /// 随后预热当前跨页的分镜。
  Future<void> settingsHostReloadAfterPreferences({required bool relayout});

  /// 单双页偏好变了：解析出的布局与当前不同就重排跨页并保持当前页。
  Future<void> settingsHostSpreadPreferenceChanged();

  /// 拨「错开一页」之前：把当前段的锚点定在当前对的前页。
  void settingsHostAnchorSpreadShift();

  /// 重装当前窗口文档（文字条要给页面让出边距）。
  Future<void> settingsHostReloadDocument();

  /// 阅读器全局「保持屏幕常亮」（没有本书覆盖时生效的那份）。
  bool get settingsHostKeepScreenAwake;

  /// 写阅读器全局「保持屏幕常亮」（面板「全局」段改这一项时分流到这里）。
  Future<void> settingsHostSetKeepScreenAwake(bool value);
}

/// 漫画阅读页阅读设置的唯一持有者。
class MangaReaderSettingsController {
  MangaReaderSettingsController({
    required MangaReaderSettingsHost host,
    required PreferencesRepository prefs,
    required FushiDatabase database,
    required MangaFullscreenController fullscreen,
    required MangaReaderOcrController ocr,
    required MangaPanelNavigator panels,
  }) : _host = host,
       _prefs = prefs,
       _database = database,
       _fullscreen = fullscreen,
       _ocr = ocr,
       _panels = panels;

  final MangaReaderSettingsHost _host;
  final PreferencesRepository _prefs;
  final FushiDatabase _database;
  final MangaFullscreenController _fullscreen;
  final MangaReaderOcrController _ocr;
  final MangaPanelNavigator _panels;

  /// 双页布局偏好：页内菜单运行时切换，默认自动（横屏双页 / 竖屏单页）。
  MangaSpreadPreference _spreadPreference = MangaSpreadPreference.auto;
  String _spreadDirection = 'rtl';

  /// 顶栏方向按钮已发出、但 [reapply] 还没读回的目标方向。[_spreadDirection] 要等
  /// 写库 + 重读完才更新，连点时第二下若按它取反，读到的还是旧值，两下写成同一个
  /// 方向（第二下被吞）。按钮与早退都以在途值为准。
  String? _pendingSpreadDirection;
  MangaReaderPreferences _preferences = const MangaReaderPreferences();
  bool _settingsOpen = false;
  bool _lookupOpen = false;
  int _zoomPercent = 100;

  /// 观看偏好快照（打开书时读一次，随文档注入 WebView）。没有页内切换入口，只在
  /// 设置里改。
  int _zoomSensitivity = kMangaZoomSensitivityDefault;

  /// 用户选的翻页动画（全局 `manga_page_animation`）；实际播放的是按墨水屏 /
  /// 系统「减弱动态效果」降级后的 [effectivePageAnimation]。
  MangaPageAnimation _pageAnimation = kMangaPageAnimationDefault;
  PageTurnAnimationSpeed _pageAnimationSpeed = PageTurnAnimationSpeed.normal;
  bool _pageTurnFollowDrag = kMangaPageTurnFollowDragDefault;

  /// 漫画「滑动翻页灵敏度」（全局 `manga_swipe_page_turn_sensitivity`，R721ZgWVSB）：
  /// 缩放手势 JS 与卷页控制器的提交阈值，见 [mangaSwipeThresholds]。
  double _swipeSensitivity = kMangaSwipePageTurnSensitivityDefault;

  /// [pageTurnMotionEnabledOf]（墨水屏主题 / 系统「减弱动态效果」；阅读器自身的
  /// 墨水屏开关在 [effectivePageAnimation] 里另判）。
  bool _motionEnabled = true;

  /// 双页配对偏移（0 / 1）与宽页独占；两者都只影响跨页配对。
  int _spreadOffset = 1;
  bool _widePageSolo = true;

  /// 「显示识别范围」（BUG-2481）：把 OCR 块框画出来。
  bool _showOcrBoxes = false;

  /// 本章生效的阅读器偏好（全局默认 + 本书覆盖）。
  MangaReaderPreferences get preferences => _preferences;
  MangaSpreadPreference get spreadPreference => _spreadPreference;

  /// 生效的阅读方向（'rtl' / 'ltr'）。
  String get spreadDirection => _spreadDirection;
  bool get rtl => _spreadDirection == 'rtl';
  int get zoomPercent => _zoomPercent;
  int get zoomSensitivity => _zoomSensitivity;
  PageTurnAnimationSpeed get pageAnimationSpeed => _pageAnimationSpeed;
  bool get pageTurnFollowDrag => _pageTurnFollowDrag;
  double get swipeSensitivity => _swipeSensitivity;
  int get spreadOffset => _spreadOffset;
  bool get widePageSolo => _widePageSolo;
  bool get showOcrBoxes => _showOcrBoxes;

  /// 阅读设置侧栏 / 快捷设置面板开着（WebView 自动滚动暂停、键盘不归正文）。
  bool get settingsOpen => _settingsOpen;

  /// 静止倍率 = 设置里的默认缩放（钳到合法区间）。换页 / 换章复位到它。
  int get restZoomPercent =>
      _preferences.zoomStart.clamp(kMangaZoomMinPercent, kMangaZoomMaxPercent);

  /// 点击翻页与热区布局只认解析后的 [preferences]（全局「点击翻页」开关已由
  /// `AppModel.mangaReaderPreferences` 折进 `tapZones == disabled`，本书覆盖压过全局，
  /// manga-19）。
  bool get tapZonePaging =>
      _preferences.tapZones != MangaTapZonePreset.disabled;
  MangaTapZoneLayout get tapZoneLayout => switch (_preferences.tapZones) {
    MangaTapZonePreset.defaultZones => MangaTapZoneLayout.defaultZones,
    MangaTapZonePreset.lShaped => MangaTapZoneLayout.lShaped,
    MangaTapZonePreset.kindle => MangaTapZoneLayout.kindle,
    MangaTapZonePreset.edge => MangaTapZoneLayout.edge,
    MangaTapZonePreset.rightAndLeft => MangaTapZoneLayout.leftRight,
    MangaTapZonePreset.disabled => MangaTapZoneLayout.disabled,
    MangaTapZonePreset.topBottom => MangaTapZoneLayout.topBottom,
  };
  MangaBackground get _background =>
      MangaBackgroundKey.fromKey(_preferences.background);

  /// 实际播放的翻页动画：墨水屏 / 系统「减弱动态效果」一律无（规则只在
  /// [effectivePageTurnAnimation] 写一次）。
  MangaPageAnimation get effectivePageAnimation => effectivePageTurnAnimation(
    _pageAnimation,
    motionEnabled: _motionEnabled && !_preferences.einkMode,
  );

  /// 一次翻页动画的时长（输入层据此判「上一步还在动」）。
  Duration get turnAnimation =>
      pageTurnAnimationDuration(effectivePageAnimation, _pageAnimationSpeed);

  /// 文字条 / 台词栏的版式：桌面右侧台词栏，触屏底部文字条。
  MangaTextStripLayout get textStripLayout => isDesktopPlatform
      ? MangaTextStripLayout.panel
      : MangaTextStripLayout.strip;

  /// 阅读器底色（[MangaBackground]）解析成一个 Flutter 颜色。
  ///
  /// `theme` 档取 `colorScheme.surface` 而不是 `scaffoldBackgroundColor`：后者在
  /// 部分主题下是纯白 / 纯黑的极值，与「跟随主题」想要的中性面色不是一回事。
  Color backgroundColor(BuildContext context) {
    if (_preferences.einkMode) return Colors.white;
    switch (_background.fixedCss) {
      case '#000':
        return Colors.black;
      case '#fff':
        return Colors.white;
      case '#2b2b2b':
        return const Color(0xFF2B2B2B);
      default:
        return _themedBackground(context);
    }
  }

  /// 同一个底色给 WebView 文档用的 CSS 值。两处**必须**同源：页图是
  /// `object-fit:contain`，非等比视口下页图四周露出的就是 body 底色，而 Scaffold
  /// 底色透过 WebView 之外的区域（顶栏让位的条、底栏）露出——两者不一致会在正文
  /// 边界切出一条色差带。
  String backgroundCss(BuildContext context) {
    if (_preferences.einkMode) return '#fff';
    final String? fixed = _background.fixedCss;
    if (fixed != null) return fixed;
    final Color c = _themedBackground(context);
    final int r = (c.r * 255.0).round().clamp(0, 255);
    final int g = (c.g * 255.0).round().clamp(0, 255);
    final int b = (c.b * 255.0).round().clamp(0, 255);
    return 'rgb($r,$g,$b)';
  }

  /// 「跟随主题」档的漫画底色：M3E 阅读配色的 [FushiReaderPalette.mangaBackground]
  /// （neutral 95 / 4——比小说纸色压一档，页图四周更沉、不抢画面，仍与 app 表面
  /// 同一色相家族）。Scaffold 与 WebView 文档底色都从这里取，保证同源。
  Color _themedBackground(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    // 全局墨水屏：表面已塌成纯黑白，不再派生带色调的中性灰（会被抖动）。
    if (isEinkTheme(context)) return scheme.surface;
    return fushiReaderPaletteFor(scheme, scheme.brightness).mangaBackground;
  }

  /// 一章装载时一次写齐本章生效的设置字段（[MangaLoadedSettings]）。
  void applyLoaded(MangaLoadedSettings settings) {
    final MangaReaderPreferences preferences = settings.readerPreferences;
    _spreadPreference = settings.spreadPreference;
    _zoomSensitivity = settings.zoomSensitivity;
    _readPageTurnPreferences();
    _widePageSolo = settings.widePageSolo;
    _preferences = preferences;
    // 全局值是默认，本书覆盖（快捷设置「错开一页」）压过它。
    _spreadOffset = preferences.spreadOffset >= 1 ? 1 : 0;
    _showOcrBoxes = preferences.showOcrBoxes;
    _spreadDirection = preferences.direction == 'ltr' ? 'ltr' : 'rtl';
    _zoomPercent = restZoomPercent;
  }

  /// 系统「减弱动态效果」/ 墨水屏主题变了：翻页动画立即推给 WebView（降成无）。
  void updateMotionEnabled(bool motionEnabled) {
    if (motionEnabled == _motionEnabled) return;
    _motionEnabled = motionEnabled;
    unawaited(pushPageAnimation());
  }

  /// 词典弹窗开 / 关：开着时暂停 WebView 自动滚动。
  void setLookupOpen(bool open) {
    _lookupOpen = open;
    unawaited(syncAutoScrollPause());
  }

  /// 设置面板或词典弹窗开着时暂停 WebView 的自动滚动。
  Future<void> syncAutoScrollPause() async {
    if (!_host.settingsHostAlive) return;
    await _host.settingsHostEvaluateJavascript(
      'window.__mangaPauseAutoScroll && window.__mangaPauseAutoScroll(${_settingsOpen || _lookupOpen});',
    );
  }

  /// 换章也是换页（反馈 8HxGrnNy3x）：新章文档以默认缩放打开，不带上一章捏出来的
  /// 放大。
  void resetSessionZoom() => _zoomPercent = restZoomPercent;

  /// 页内缩放回报（捏合 / Ctrl+滚轮每一步一次）。倍率只是下次重建窗口文档的初值和
  /// 右键菜单（打开时现读）的文案，release 下没有任何 build 消费者，直接赋值即可。
  /// 返回是否变了。
  bool noteZoomReported(int percent) {
    if (_zoomPercent == percent) return false;
    _zoomPercent = percent;
    return true;
  }

  /// 页内缩放（右键菜单 ± / 捏合 / 滚轮 / 双击）只是本次阅读的会话状态。
  ///
  /// BUG-2782：此前它们都回写「默认缩放」偏好（`manga_zoom_percent`），笔记本
  /// 触控板随手一捏就把 110% 钉成以后每本漫画的起始缩放，「适应屏幕」看起来
  /// 装不下整页。默认缩放只归设置项写。
  Future<void> setZoomPercent(int value) async {
    final int normalized = value.clamp(
      kMangaZoomMinPercent,
      kMangaZoomMaxPercent,
    );
    if (_zoomPercent == normalized) return;
    _zoomPercent = normalized;
    _host.settingsHostChanged();
    await _host.settingsHostEvaluateJavascript(
      'window.__mangaSetZoom && '
      'window.__mangaSetZoom($normalized);',
    );
  }

  /// 从全局偏好读翻页动画三项（效果 / 速度 / 跟手）与滑动灵敏度。
  void _readPageTurnPreferences() {
    _pageAnimation = mangaPageAnimationFromKey(_prefs.mangaPageAnimation);
    _pageAnimationSpeed = PageTurnAnimationSpeed.fromKey(
      _prefs.mangaPageAnimationSpeed,
    );
    _pageTurnFollowDrag = _prefs.mangaPageTurnFollowDrag;
    _swipeSensitivity = _prefs.mangaSwipePageTurnSensitivity;
  }

  /// 把当前生效的翻页动画与滑动翻页阈值推给已加载的文档（不重建 WebView 文档）。
  /// 窗口重载时文档生成器直接读同一组字段，两条路径同源。
  Future<void> pushPageAnimation() async {
    final MangaPageAnimation effective = effectivePageAnimation;
    try {
      await _host.settingsHostEvaluateJavascript(
        'window.__mangaSetPageAnimation && '
        "window.__mangaSetPageAnimation('${effective.key}', "
        '${_pageAnimationSpeed.durationMs}, $_pageTurnFollowDrag);'
        'window.__mangaSetSwipeThresholds && '
        'window.__mangaSetSwipeThresholds('
        '${mangaSwipeThresholdsJs(mangaSwipeThresholds(_swipeSensitivity))});',
      );
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.pushPageAnimation',
        error,
        stack,
      );
    }
  }

  /// 阅读器面板改了翻页设置（动画三项 + 滑动灵敏度）：写全局偏好，立即推给当前文档。
  Future<void> _setPageTurnSettings(MangaPageTurnSettings value) async {
    await _prefs.setMangaPageAnimation(value.animation.key);
    await _prefs.setMangaPageAnimationSpeed(value.speed.key);
    await _prefs.setMangaPageTurnFollowDrag(value.followDrag);
    await _prefs.setMangaSwipePageTurnSensitivity(value.swipeSensitivity);
    if (!_host.settingsHostAlive) return;
    _pageAnimation = value.animation;
    _pageAnimationSpeed = value.speed;
    _pageTurnFollowDrag = value.followDrag;
    _swipeSensitivity = normalizeMangaSwipePageTurnSensitivity(
      value.swipeSensitivity,
    );
    _host.settingsHostChanged();
    await pushPageAnimation();
  }

  /// 页内菜单切换布局偏好（自动 / 单页 / 双页）。
  Future<void> setSpreadPreference(MangaSpreadPreference preference) async {
    if (preference == _spreadPreference) return;
    _spreadPreference = preference;
    _host.settingsHostChanged();
    unawaited(_prefs.setMangaSpreadPreference(preference.key));
    await _host.settingsHostSpreadPreferenceChanged();
  }

  /// 自动 → 单页 → 双页 → 自动。三态用一颗按钮循环，比弹菜单少一次点击，且能折进
  /// 溢出菜单（菜单里没法再套菜单）。
  Future<void> cycleSpreadPreference() =>
      setSpreadPreference(switch (_spreadPreference) {
        MangaSpreadPreference.auto => MangaSpreadPreference.single,
        MangaSpreadPreference.single => MangaSpreadPreference.double,
        MangaSpreadPreference.double => MangaSpreadPreference.auto,
      });

  /// 顶栏方向按钮：以在途目标方向为准取反（连点不丢）。
  Future<void> toggleDirection() => setSpreadDirection(
    (_pendingSpreadDirection ?? _spreadDirection) == 'rtl' ? 'ltr' : 'rtl',
  );

  /// 写本书覆盖的阅读方向并重应用（顶栏方向按钮、右键菜单、快捷设置同一执行体）。
  Future<void> setSpreadDirection(String direction) async {
    final String normalized = direction == 'ltr' ? 'ltr' : 'rtl';
    if ((_pendingSpreadDirection ?? _spreadDirection) == normalized) return;
    final EpubBookRow? row = _host.settingsHostBookRow;
    if (row == null || row.uid.isEmpty) return;
    _pendingSpreadDirection = normalized;
    try {
      if (!await _patchOverride(row.uid, <String, Object?>{
        'direction': normalized,
      })) {
        return;
      }
      if (!_host.settingsHostAlive) return;
      _panels.reset();
      await reapply();
    } finally {
      // 只有最后一次点击负责清空：更早的那次收尾时在途值已是后来者的。
      if (_pendingSpreadDirection == normalized) _pendingSpreadDirection = null;
    }
  }

  /// 读出本书现有覆盖、并入 [patch] 后写回。覆盖行损坏（非对象 JSON）按空覆盖
  /// 处理而不是抛——顶栏按钮走 `unawaited`，抛出去就是未处理的异步异常。
  /// 写库失败记日志并提示，返回 false 让调用方别再按新值重排。
  Future<bool> _patchOverride(String uid, Map<String, Object?> patch) async {
    try {
      final Map<String, Object?> values = await _readOverride(uid);
      await _database.setMangaReaderOverride(uid, <String, Object?>{
        ...values,
        ...patch,
      });
      return true;
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.patchReaderOverride',
        error,
        stack,
      );
      _showSaveFailed();
      return false;
    }
  }

  /// 本书覆盖（未删除的那行解出的对象；没有 / 非对象时为空表）。
  Future<Map<String, Object?>> _readOverride(String uid) async {
    final MangaReaderOverrideRow? saved = await _database
        .getMangaReaderOverride(uid);
    if (saved == null || saved.deleted) return <String, Object?>{};
    final Object? decoded = jsonDecode(saved.overridesJson);
    return decoded is Map
        ? decoded.cast<String, Object?>()
        : <String, Object?>{};
  }

  void _showSaveFailed() {
    if (!_host.settingsHostAlive) return;
    ScaffoldMessenger.of(
      _host.settingsHostContext,
    ).showSnackBar(FushiSnackBar(content: Text(t.manga_reader_save_failed)));
  }

  /// 切换识别范围显示：当前文档直接改 body class，之后重建的文档按状态带上 class。
  Future<void> toggleOcrBoxes() async {
    final bool next = !_showOcrBoxes;
    _showOcrBoxes = next;
    _preferences = _preferences.copyWithJson(<String, Object?>{
      'showOcrBoxes': next,
    });
    _host.settingsHostChanged();
    final EpubBookRow? row = _host.settingsHostBookRow;
    if (row != null && row.uid.isNotEmpty) {
      await _patchOverride(row.uid, <String, Object?>{'showOcrBoxes': next});
    }
    if (!_host.settingsHostAlive) return;
    try {
      await _host.settingsHostEvaluateJavascript(
        "document.body.classList.toggle('ocr-boxes-visible', ${next ? 'true' : 'false'});",
      );
    } catch (_) {
      // WebView 还没就绪 / 已报废：下一份文档会按状态带上 class。
    }
  }

  /// 顶栏「台词文字条」开关：与 [toggleOcrBoxes] 同样写本书覆盖，再重建文档
  /// （页面要给文字条 / 台词栏让出边距）。
  Future<void> toggleTextStrip() async {
    final bool next = !_preferences.bubbleTextStrip;
    _preferences = _preferences.copyWithJson(<String, Object?>{
      'bubbleTextStrip': next,
    });
    _host.settingsHostChanged();
    final EpubBookRow? row = _host.settingsHostBookRow;
    if (row != null && row.uid.isNotEmpty) {
      await _patchOverride(row.uid, <String, Object?>{'bubbleTextStrip': next});
    }
    if (!_host.settingsHostAlive) return;
    await _host.settingsHostReloadDocument();
  }

  /// 完整的阅读设置侧栏（本书覆盖 / 全局默认两层、翻页动画、工具栏布局、OCR 设置）。
  Future<void> showReaderSettings() async {
    final EpubBookRow? row = _host.settingsHostBookRow;
    if (row == null || row.uid.isEmpty || !_host.settingsHostAlive) return;
    Map<String, Object?> override = <String, Object?>{};
    try {
      override = await _readOverride(row.uid);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.readerSettingsLoad',
        error,
        stack,
      );
    }
    if (!_host.settingsHostAlive) return;
    _settingsOpen = true;
    await syncAutoScrollPause();
    try {
      final BuildContext context = _host.settingsHostContext;
      if (!context.mounted) return;
      await showMangaReaderSettingsSheet(
        context: context,
        pageTurn: MangaPageTurnSettings(
          animation: _pageAnimation,
          speed: _pageAnimationSpeed,
          followDrag: _pageTurnFollowDrag,
          swipeSensitivity: _swipeSensitivity,
        ),
        onPageTurnChanged: _setPageTurnSettings,
        onEditToolbarLayout: () => unawaited(_showControlLayoutEditor()),
        globalDefaults: _prefs.mangaReaderPreferences
            .copyWithJson(<String, Object?>{
              if (_fullscreen.supported)
                'fullscreen': _fullscreen.isWindowFullscreen,
              'keepScreenOn': _host.settingsHostKeepScreenAwake,
            }),
        overrides: override,
        onChanged: (Map<String, Object?> value) async {
          // 只有落库失败才抛给面板（面板据此回滚）。落库已成功时重应用出错
          // 不能再抛：面板会回滚成旧值，而库里已是新值，下次开书两边对不上。
          await _database.setMangaReaderOverride(row.uid, value);
          await _reapplyLogged('MangaFushiPage.readerSettingsApply');
        },
        // 面板切到「全局」时的写入：稀疏补丁合进**偏好里的**全局默认（不是上面
        // 那份叠了窗口全屏 / 常亮运行态的副本），再按本书覆盖重应用。
        // 「保持屏幕常亮」的全局值就是阅读器全局偏好 keep_screen_awake（上面
        // 副本里填的也是它），分流写过去（反馈 lIoB_rGP7l）。
        onGlobalChanged: (Map<String, Object?> patch) async {
          final ({Map<String, Object?> mangaPatch, bool? keepScreenAwake})
          split = splitMangaGlobalPatch(patch);
          final bool? keepScreenAwake = split.keepScreenAwake;
          if (keepScreenAwake != null) {
            await _host.settingsHostSetKeepScreenAwake(keepScreenAwake);
          }
          if (split.mangaPatch.isNotEmpty) {
            await _prefs.setMangaReaderPreferences(
              _prefs.mangaReaderPreferences.copyWithJson(split.mangaPatch),
            );
          }
          await _reapplyLogged('MangaFushiPage.readerSettingsApply');
        },
        ocrSettings: _host.settingsHostOcrSettings(),
        supportedDeviceKeys: <String>{
          if (Platform.isAndroid || Platform.isIOS || _fullscreen.supported)
            'fullscreen',
          'keepScreenOn',
          if (Platform.isAndroid) 'invertVolumeKeys',
        },
      );
    } finally {
      _settingsOpen = false;
      await syncAutoScrollPause();
    }
    if (_host.settingsHostAlive) unawaited(_ocr.maybeStartVolume());
  }

  /// 快捷设置面板：阅读方向 / 单双页 / 缩放 / 底色 / 亮度。写入与「全部设置」同一份
  /// 本书覆盖并同样重应用；方向单独走 [setSpreadDirection]（与顶栏方向按钮同一
  /// 执行体，连点不丢）。
  Future<void> showQuickSettings() async {
    final EpubBookRow? row = _host.settingsHostBookRow;
    if (row == null || row.uid.isEmpty || !_host.settingsHostAlive) return;
    _settingsOpen = true;
    await syncAutoScrollPause();
    bool openAll = false;
    try {
      final BuildContext context = _host.settingsHostContext;
      if (!context.mounted) return;
      openAll =
          await showMangaReaderQuickSettingsSheet(
            context: context,
            preferences: _preferences,
            currentMode: _host.settingsHostMode,
            spreadPreference: _spreadPreference,
            onSpreadPreferenceChanged: (MangaSpreadPreference value) =>
                unawaited(setSpreadPreference(value)),
            onPatch: (Map<String, Object?> patch) async {
              if (patch.length == 1 && patch['direction'] is String) {
                await setSpreadDirection(patch['direction']! as String);
                return;
              }
              if (patch.containsKey('spreadOffset')) {
                _host.settingsHostAnchorSpreadShift();
              }
              if (!await _patchOverride(row.uid, patch)) {
                throw StateError('manga reader override not saved');
              }
              if (!_host.settingsHostAlive) return;
              await _reapplyLogged('MangaFushiPage.quickSettingsApply');
            },
          ) ??
          false;
    } finally {
      _settingsOpen = false;
      await syncAutoScrollPause();
    }
    if (openAll && _host.settingsHostAlive) await showReaderSettings();
  }

  /// 重应用；出错只记日志（落库已成功，面板不能回滚）。
  Future<void> _reapplyLogged(String where) async {
    try {
      await reapply();
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(where, error, stack);
    }
  }

  /// 打开工具栏布局编辑器（阅读设置面板里的入口）。写偏好后页面重建，chrome 下一帧
  /// 按新布局排，编辑器开着也能看到实时变化。
  Future<void> _showControlLayoutEditor() async {
    if (!_host.settingsHostAlive) return;
    await showMangaControlLayoutEditorSheet(
      context: _host.settingsHostContext,
      read: (bool compact) =>
          _host.settingsHostControlLayoutFor(compact: compact),
      write: (bool compact, MangaControlLayout layout) async {
        await _host.settingsHostSetControlLayoutFor(
          compact: compact,
          layout: layout,
        );
        if (_host.settingsHostAlive) _host.settingsHostChanged();
      },
    );
  }

  /// 重新读这本书的每作品覆盖、与全局默认合并后应用到当前会话。
  ///
  /// 只动「改完即可见」的视觉 / 手势字段；阅读模式变化会连带重建单元边界（与顶栏
  /// 切换同一条路径）。
  Future<void> reapply() async {
    final EpubBookRow? row = _host.settingsHostBookRow;
    final MokuroPayload? payload = _host.settingsHostPayload;
    if (row == null || payload == null || !_host.settingsHostAlive) return;
    MangaReaderPreferences prefs = _prefs.mangaReaderPreferences;
    bool hasModeOverride = false;
    bool hasFullscreenOverride = false;
    bool hasKeepScreenOnOverride = false;
    if (row.uid.isNotEmpty) {
      try {
        final MangaReaderOverrideRow? override = await _database
            .getMangaReaderOverride(row.uid);
        if (override != null && !override.deleted) {
          final Object? decoded = jsonDecode(override.overridesJson);
          if (decoded is Map) {
            final Map<String, Object?> map = decoded.cast<String, Object?>();
            hasFullscreenOverride = map['fullscreen'] is bool;
            hasKeepScreenOnOverride = map['keepScreenOn'] is bool;
            hasModeOverride =
                map.containsKey('mode') || map.containsKey('autoMode');
            prefs = MangaReaderPreferences.resolve(prefs, map);
          }
        }
      } on Object catch (error, stack) {
        ErrorLogService.instance.log(
          'MangaFushiPage.reapplyReaderPreferences',
          error,
          stack,
        );
      }
    }
    if (!_host.settingsHostAlive) return;
    final MangaReadingMode nextMode = mangaResolveReaderMode(
      preferences: prefs,
      payload: payload,
      hasModeOverride: hasModeOverride,
      legacyMode: row.mangaReadingMode,
    );
    // 与开书（[MangaChapterLoader]）同一口径：桌面窗口全屏只听本书显式覆盖；没有
    // 覆盖（含「恢复默认」清掉覆盖）时窗口保持现状，不拿全局默认去强切全屏。
    final bool fullscreenChanged = _fullscreen.preferenceChanges(
      hasOverride: hasFullscreenOverride,
      next: prefs.fullscreen,
      previous: _preferences.fullscreen,
    );
    // 跨页偏移（封面算不算第 0 页）改了也要重排跨页序列：它和阅读模式一样决定页序
    // 配对（快捷设置「错开一页」立即生效）。
    final int nextSpreadOffset = prefs.spreadOffset >= 1 ? 1 : 0;
    final bool spreadOffsetChanged = nextSpreadOffset != _spreadOffset;
    _spreadOffset = nextSpreadOffset;
    // 会话缩放（捏合 / 滚轮）与默认缩放是两份状态（BUG-2782）：只有默认缩放本身
    // 被改了才跟过去，改背景、点击区这类无关项不能把缩放跳回默认值。缩放方式也算
    // 相关项（BUG-2845）：选「适应屏幕」就是要整页重新适配，会话里捏出来的放大不能
    // 留着把页面继续裁掉。
    final bool resetSessionZoom =
        prefs.zoomStart != _preferences.zoomStart ||
        prefs.scaleType != _preferences.scaleType;
    final bool relayout = _host.settingsHostRelayout(
      nextMode,
      spreadOffsetChanged: spreadOffsetChanged,
    );
    _preferences = prefs;
    _showOcrBoxes = prefs.showOcrBoxes;
    // 翻页动画只认全局 `manga_page_animation`（animateTransitions 是它的旧投影，
    // 作品覆盖里残留的旧值不再生效）；墨水屏的降级在 [effectivePageAnimation]。
    _readPageTurnPreferences();
    _spreadDirection = prefs.direction == 'ltr' ? 'ltr' : 'rtl';
    if (resetSessionZoom) _zoomPercent = restZoomPercent;
    _host.settingsHostChanged();
    _host.settingsHostPreferencesApplied(prefs);
    try {
      // 保持亮屏同理：没有本书覆盖时回到全局「保持屏幕常亮」（openMedia 的口径）。
      await setScreenWakelock(
        enable: hasKeepScreenOnOverride
            ? prefs.keepScreenOn
            : _host.settingsHostKeepScreenAwake,
        source: 'manga settings',
      );
      if (fullscreenChanged) {
        await _fullscreen.applyPreference(prefs.fullscreen);
      }
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.devicePreferences',
        error,
        stack,
      );
      _showSaveFailed();
    }

    // 上面每个 await 期间页面都可能已被关掉（顶栏方向按钮是 unawaited 调进来的）。
    if (!_host.settingsHostAlive) return;
    await _host.settingsHostReloadAfterPreferences(relayout: relayout);
    if (!_host.settingsHostAlive) return;
    // 不 await：触发方式切回「进入即识别」时可能要弹 Google Lens 告知框，那不该挂
    // 在设置面板的保存链上（保存期间面板锁输入）。
    unawaited(_ocr.maybeStartVolume());
    await syncAutoScrollPause();
  }
}
